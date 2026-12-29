import AppKit

// One outstanding XPC request per connection. Only the launchd system
// service with the same code signature as the embedded helper is accepted.
@MainActor
private final class FanRequest {
    private let connection: NSXPCConnection
    private(set) var result: String?

    init(_ command: FanCommand) throws {
        let data = try JSONEncoder().encode(command)
        guard let requirement = FanService.requirement(for: try FanAuthorization.helperHash()) else {
            throw FanStop.refused
        }
        connection = NSXPCConnection(machServiceName: FanService.name, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.resume()
        // Foundation invokes errors on the XPC queue, including after an update
        // when the previous helper correctly rejects the new app signature.
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            Task { @MainActor in self?.result = "unavailable" }
        }
        guard let service = proxy as? FanServiceProtocol else {
            connection.invalidate()
            throw FanStop.refused
        }
        service.perform(data) { @Sendable [weak self] response in
            Task { @MainActor in self?.result = response }
        }
    }

    func close() { connection.invalidate() }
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

    @Published private(set) var helperReady = false
    @Published private(set) var configuring = false
    @Published private(set) var hasHelper = FanAuthorization.present

    func checkHelper() async {
        hasHelper = FanAuthorization.present
        guard hasHelper, let ping = try? FanRequest(.ping) else { helperReady = false; return }
        defer { ping.close() }
        let deadline = ContinuousClock.now + .seconds(4)
        while ping.result == nil && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(75))
        }
        if !Task.isCancelled { helperReady = ping.result == FanService.ready }
    }

    func configureHelper(removing: Bool = false) {
        guard !busy, !configuring else { return }
        configuring = true
        message = "Waiting for macOS approval…"
        Task {
            defer { configuring = false }
            let process = Process()
            do {
                let script = try FanAuthorization.script(removing: removing)
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
            } catch {
                message = "Open the signed copy in /Applications/SenseArc.app."
                return
            }
            while process.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
            await checkHelper()
            if process.terminationStatus != 0 {
                message = "Setup cancelled or unavailable. Check Login Items in System Settings."
            } else if removing {
                message = hasHelper ? "Couldn’t remove the fan helper." : "Fan helper removed."
            } else {
                message = helperReady ? "Fan helper ready." : "Helper unavailable. Check Login Items in System Settings."
            }
        }
    }

    func start(releaseOnly: Bool = false) {
        guard helperReady, !busy, !configuring else { return }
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
            let command: FanCommand = releaseOnly ? .restore(channel.id) : .start(channel.id, request.arguments)
            guard let call = try? FanRequest(command) else {
                helperReady = false
                message = "Check the installed fan helper."
                return
            }
            defer { call.close() }
            var started: ContinuousClock.Instant?
            var stopping: ContinuousClock.Instant?
            let deadline = ContinuousClock.now + .seconds(6)
            while call.result == nil {
                let now = ContinuousClock.now
                if !channel.connected && started == nil && !cancelling && now >= deadline { stop() }
                if !cancelling && !channel.pulse() { stop() }
                if cancelling {
                    if stopping == nil { stopping = now }
                    if let stopping, now >= stopping + .seconds(15) { break }
                } else if channel.connected && !releaseOnly,
                          let smc = SMCReader(), smc.mode(0) == 1, smc.mode(1) == 1 {
                    if started == nil { started = now }
                    if let duration = request.duration {
                        let elapsed = (started ?? now).duration(to: now).components.seconds
                        let remaining = max(0, duration - Int(elapsed))
                        message = "\(request.mode.title) · \(remaining / 60)m \(remaining % 60)s remaining"
                    } else {
                        message = "Boost active · \(FanPlan.boostRPM.formatted()) RPM"
                    }
                } else if channel.connected || started != nil {
                    message = "Verifying fan modes…"
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
            channel.disconnect()
            let reason = call.result.flatMap(FanStop.init(rawValue:))
            if reason == nil { helperReady = false }
            await refresh()
            if !automatic && (started != nil || releaseOnly || reason == nil) {
                message = FanStop.restoreFailed.message
            } else {
                message = reason?.message ?? "Fan helper disconnected. Check fan control."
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
