import AppKit
import CryptoKit
import Security

// A session never installs a daemon or stores credentials. Run a pinned copy of
// the embedded tool from a temporary, root-owned directory for this session only.
enum FanAuthorization {
    static let helper = "/Applications/DiskArc.app/Contents/Helpers/DiskArcFan"

    // Dynamic validation identifies the running app. Also verify that its
    // on-disk signature seals the embedded helper before approving a digest.
    static func validatesBundle(_ bundle: SecStaticCode) -> Bool {
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(bundle, flags, nil) == errSecSuccess
    }

    static func script(id: UUID, plan: FanPlan, releaseOnly: Bool) throws -> String {
        guard Bundle.main.bundleURL.path == "/Applications/DiskArc.app",
              FanPlan(arguments: plan.arguments) != nil else { throw FanStop.unsupported }
        let url = URL(fileURLWithPath: helper)
        let file = try Data(contentsOf: url)
        var code: SecCode?
        var bundle: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &bundle) == errSecSuccess, let bundle,
              validatesBundle(bundle), try Data(contentsOf: url) == file else { throw FanStop.refused }
        let hash = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
        let numbers = releaseOnly ? "release" : plan.arguments.map(String.init).joined(separator: " ")
        let prompt = releaseOnly
            ? "DiskArc wants to release manual fan settings and restore macOS automatic control."
            : "DiskArc wants to start \(plan.mode.title) (up to \(plan.allowedRPM.upperBound) RPM)."
        // The path is fixed. Interpolations are a digest, a UUID and integers only.
        let command = """
        set -eu
        umask 077
        dir=$(/usr/bin/mktemp -d /private/var/run/DiskArc.XXXXXXXX)
        cd "$dir"
        trap '/bin/rm -f ./fan; /bin/rmdir "$dir"' EXIT
        /bin/cat \(helper) > ./fan
        test "$(/usr/bin/openssl dgst -sha256 < ./fan)" = "\(hash)"
        /bin/chmod 500 ./fan
        /usr/bin/codesign --verify --strict ./fan
        /usr/bin/env -i PATH=/usr/bin:/bin "$dir/fan" \(id.uuidString) \(getpid()) \(getuid()) \(numbers)
        """
        let escaped = command.replacingOccurrences(of: "\"", with: "\\\"")
        return """
        with timeout of 1100 seconds
            do shell script "\(escaped)" with prompt "\(prompt)" with administrator privileges
        end timeout
        """
    }
}

@MainActor
final class FanController: ObservableObject {
    @Published var showingControls = false
    @Published var plan = FanPlan()
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var snapshot: FanSnapshot?
    @Published private(set) var unavailable: FanStop?
    private let reader = SensorReader()
    private var link: FanLink?
    private var session: Task<Void, Never>?
    private var cancelling = false

    var automatic: Bool {
        snapshot?.fans.allSatisfy { $0.mode == 0 || $0.mode == 3 } == true
    }

    var blocked: FanStop? {
        guard let snapshot else { return unavailable ?? .missing }
        do {
            _ = try FanSession(plan: plan).preflight(snapshot)
            return nil
        } catch let error as FanStop { return error }
        catch { return .unsupported }
    }

    func refresh() async {
        let reading = await reader.sample()
        do {
            guard let smc = SMCReader() else { throw FanStop.unsupported }
            snapshot = try smc.snapshot(reading)
            unavailable = nil
        } catch {
            snapshot = nil
            unavailable = error as? FanStop ?? .missing
        }
    }

    func start(releaseOnly: Bool = false) {
        guard !busy else { return }
        busy = true
        cancelling = false
        message = "Checking both fans…"
        let request = plan
        session = Task {
            defer {
                link?.disconnect()
                link = nil
                busy = false
                session = nil
            }
            await refresh()
            if cancelling { message = FanStop.stopped.message; return }
            if !releaseOnly, let reason = blocked { message = reason.message; return }
            guard let channel = FanLink() else { message = "Couldn’t start the local safety check."; return }
            link = channel
            let process = Process()
            let output = Pipe()
            do {
                let script = try FanAuthorization.script(id: channel.id, plan: request, releaseOnly: releaseOnly)
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                try process.run()
            } catch {
                message = "Open the installed copy in Applications and check its signature."
                return
            }
            message = "Waiting for macOS approval…"
            var started: Date?
            let deadline = ContinuousClock.now + .seconds(120)
            while process.isRunning {
                if !channel.connected && started == nil && !cancelling && ContinuousClock.now >= deadline {
                    stop()
                    message = "Approval expired. Cancel the system prompt and try again."
                }
                if !cancelling && !channel.pulse() { channel.disconnect() }
                if channel.connected && !cancelling && !releaseOnly,
                   let smc = SMCReader(), smc.mode(0) == 1, smc.mode(1) == 1 {
                    let now = Date()
                    if started == nil { started = now }
                    let remaining = max(0, request.duration - Int(now.timeIntervalSince(started ?? now)))
                    message = "\(request.mode.title) · \(remaining / 60)m \(remaining % 60)s remaining"
                } else if channel.connected || started != nil {
                    message = "Verifying fan modes…"
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
            channel.disconnect()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            await refresh()
            if (started != nil || releaseOnly) && !automatic {
                message = FanStop.restoreFailed.message
            } else if let reason = FanStop(rawValue: result) {
                message = reason.message
            } else {
                message = automatic ? "Approval cancelled or helper unavailable." : FanStop.restoreFailed.message
            }
        }
    }

    func stop() {
        guard busy else { return }
        cancelling = true
        link?.disconnect()
        message = "Stopping session…"
    }
}
