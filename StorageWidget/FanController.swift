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

// A new session can follow only an explicitly requested and verified handoff.
// Lost heartbeats, sleep, hardware faults and Manual expiry always turn control off.
enum FanControlState {
    case off, running, switching, stopping, recovering

    var enabled: Bool { self == .running || self == .switching }

    func afterRelease(_ reason: FanStop?, automatic: Bool) -> Self {
        self == .switching && reason == .switching && automatic ? .running : .off
    }
}

@MainActor
final class FanController: ObservableObject {
    @Published var showingControls = false
    @Published var plan = FanPlan() {
        didSet {
            if plan.curve != oldValue.curve {
                defaults.set(plan.curve.arguments, forKey: Self.curveKey)
            }
        }
    }
    private static let curveKey = "fanCurvePoints"
    private let defaults: UserDefaults
    @Published private(set) var state = FanControlState.off
    var busy: Bool { state != .off }
    var enabled: Bool { state.enabled }
    @Published private(set) var message = ""
    @Published private(set) var snapshot: FanSnapshot?
    @Published private(set) var unavailable: FanStop?
    private let reader = SensorReader()
    private var link: FanLink?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.array(forKey: Self.curveKey) as? [Int],
           let curve = FanCurve(arguments: stored) {
            plan.curve = curve
        }
    }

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
        let reading = await reader.sample(includeCPUProbes: true)
        do {
            guard let smc = SMCReader() else { throw FanStop.unsupported }
            snapshot = try smc.snapshot(reading)
            if unavailable != nil { unavailable = nil }
        } catch {
            if snapshot != nil { snapshot = nil }
            let reason = error as? FanStop ?? .missing
            if unavailable != reason { unavailable = reason }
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

    func setEnabled(_ enabled: Bool) {
        guard enabled else { stop(); return }
        guard blocked == nil else { return }
        start(releaseOnly: false)
    }

    func recover() { start(releaseOnly: true) }

    private func start(releaseOnly: Bool) {
        guard helperReady, !busy, !configuring else { return }
        state = releaseOnly ? .recovering : .running
        message = "Checking both fans…"
        Task {
            defer { state = .off }
            var switching = false
            repeat {
                // Let the fans spin down under macOS after leaving a faster mode.
                // Any safety block other than a high starting speed ends the handoff.
                let deadline = ContinuousClock.now + .seconds(6)
                while true {
                    await refresh()
                    guard state != .stopping else { message = FanStop.stopped.message; return }
                    guard !releaseOnly, let reason = blocked else { break }
                    guard switching, reason == .higher, ContinuousClock.now < deadline else {
                        message = reason.message
                        return
                    }
                    message = "Waiting for fan speeds to settle…"
                    try? await Task.sleep(for: .milliseconds(300))
                }
                let reason = await run(releaseOnly: releaseOnly)
                guard state.afterRelease(reason, automatic: automatic) == .running else { return }
                state = .running
                switching = true
            } while enabled
        }
    }

    // The helper still receives every heartbeat. Only publish visible changes to the panel.
    func updateRunningMessage(for request: FanPlan, elapsed: Int) {
        let text: String
        if let duration = request.duration {
            let remaining = max(0, duration - elapsed)
            text = "\(request.mode.title) · \(remaining / 60)m \(remaining % 60)s remaining"
        } else {
            text = request.mode == .curve ? "Curve active" : "Boost active · \(FanPlan.boostRPM.formatted()) RPM"
        }
        if message != text { message = text }
    }

    private func run(releaseOnly: Bool) async -> FanStop? {
        guard let channel = FanLink() else { message = "Couldn’t start the local safety check."; return nil }
        link = channel
        defer { channel.disconnect(); link = nil }
        let request = plan
        let command: FanCommand = releaseOnly ? .restore(channel.id) : .start(channel.id, request.arguments)
        guard let call = try? FanRequest(command) else {
            helperReady = false
            message = "Check the installed fan helper."
            return nil
        }
        defer { call.close() }
        var started: ContinuousClock.Instant?
        var stopping: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(6)
        while call.result == nil {
            let now = ContinuousClock.now
            if state == .running || state == .recovering {
                if !channel.connected && now >= deadline || !channel.pulse(plan: releaseOnly ? nil : plan) {
                    stop()
                } else if channel.connected && !releaseOnly && request.mode != plan.mode {
                    // The helper acknowledges only after both fans have been released.
                    state = .switching
                    message = FanStop.switching.message
                }
            }
            if state == .stopping || state == .switching {
                if stopping == nil { stopping = now }
                if let stopping, now >= stopping + .seconds(15) { break }
            } else if channel.connected && !releaseOnly,
                      let smc = SMCReader(), smc.mode(0) == 1, smc.mode(1) == 1 {
                if started == nil { started = now }
                let elapsed = (started ?? now).duration(to: now).components.seconds
                updateRunningMessage(for: request, elapsed: Int(elapsed))
            } else if channel.connected || started != nil {
                let verifying = "Verifying fan modes…"
                if message != verifying { message = verifying }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        channel.disconnect()
        let reason = call.result.flatMap(FanStop.init(rawValue:))
        if reason == nil { helperReady = false }
        await refresh()
        if !automatic && (started != nil || releaseOnly || reason == nil || reason == .switching) {
            message = FanStop.restoreFailed.message
            return .restoreFailed
        } else if state == .stopping && reason == .switching {
            message = FanStop.stopped.message
        } else {
            message = reason?.message ?? "Fan helper disconnected. Check fan control."
        }
        return reason
    }

    func stop() {
        guard busy else { return }
        state = .stopping
        link?.disconnect()
        message = "Returning fans to macOS…"
    }
}
