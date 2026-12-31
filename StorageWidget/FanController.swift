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

// Idle keeps Curve armed while macOS owns both fans. Faults use a separate retry timer.
enum FanControlState {
    case off, running, idle, switching, stopping, recovering, pausing, waiting

    var enabled: Bool { self == .running || self == .idle || self == .switching || self == .waiting || self == .pausing }

    var canEdit: Bool { self == .off || self == .running || self == .idle || self == .switching }

    func shouldRetry(_ reason: FanStop) -> Bool {
        enabled && reason != .finished && reason != .switching && reason != .idle
    }

    func afterRelease(_ reason: FanStop?, automatic: Bool) -> Self {
        guard automatic else { return .off }
        if self == .running && reason == .idle { return .idle }
        if self == .switching && (reason == .switching || reason == .idle) { return .running }
        return .off
    }
}

@MainActor
final class FanController: ObservableObject {
    @Published var showingControls = false
    @Published var plan = FanPlan() {
        didSet {
            if enabled && plan.mode != oldValue.mode { retry.begin(plan.mode) }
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
    private let retry = FanRetry()
    private var sleeping = false
    private var interruption: FanStop?
    private let log = FanLog.shared
    @Published var logNotice: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.array(forKey: Self.curveKey) as? [Int],
           let curve = FanCurve(arguments: stored, migratingSavedCurve: true) {
            plan.curve = curve
            if curve.arguments != stored { defaults.set(curve.arguments, forKey: Self.curveKey) }
        }
    }

    var automatic: Bool {
        snapshot?.fans.allSatisfy { $0.mode == 0 || $0.mode == 3 } == true
    }

    var blocked: FanStop? {
        let reason = preflightIssue
        return reason == .idle ? nil : reason
    }

    private var preflightIssue: FanStop? {
        guard let snapshot else { return unavailable ?? .missing }
        do {
            _ = try FanSession(plan: plan).preflight(snapshot, resuming: state == .idle)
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
        guard helperReady, !busy, !configuring, !sleeping else { return }
        retry.begin(plan.mode)
        state = releaseOnly ? .recovering : .running
        launch(releaseOnly: releaseOnly, retrying: false)
    }

    private func launch(releaseOnly: Bool, retrying: Bool) {
        message = "Checking both fans…"
        Task {
            let (report, activeMode) = await control(releaseOnly: releaseOnly, retrying: retrying)
            let mode = releaseOnly ? "Restore" : activeMode.title
            let trigger = report.reason == .restoreFailed ? report.reason : (interruption ?? report.reason)
            interruption = nil
            var nextRetry: Date?
            if state.shouldRetry(trigger) {
                nextRetry = scheduleRetry(after: trigger)
            } else {
                state = .off
                message = trigger.message
            }
            log.record(trigger, "mode=\(mode) selectedMode=\(plan.mode.title) retryAttempt=\(retrying) automatic=\(automatic)"
                + " nextRetry=\(nextRetry?.ISO8601Format() ?? "none") \(report.details)")
        }
    }

    private func control(releaseOnly: Bool, retrying: Bool) async -> (FanReport, FanPlan.Mode) {
        if retrying {
            await checkHelper()
            guard state == .running else { return (FanReport(.stopped), plan.mode) }
            guard helperReady else { return (FanReport(.helperUnavailable), plan.mode) }
        }
        var switching = false
        while true {
            var deadline = ContinuousClock.now + .seconds(6)
            while true {
                await refresh()
                guard state == .running || state == .recovering || state == .idle else {
                    return (FanReport(.stopped), plan.mode)
                }
                guard !releaseOnly, let reason = preflightIssue else { break }
                let settling = reason == .higher || reason == .settling
                if reason == .idle || (state == .idle && plan.mode == .curve && settling) {
                    // No XPC session or fan writes while macOS is managing the pair.
                    if state != .idle { state = .idle }
                    let text = reason == .idle ? idleMessage : reason.message
                    if message != text { message = text }
                    try? await Task.sleep(for: .seconds(2))
                    deadline = ContinuousClock.now + .seconds(6)
                    continue
                }
                // The system target can rise before the motors have spun up from zero.
                let spinningUp = state == .idle && reason == .stalled
                guard (switching && settling) || spinningUp, ContinuousClock.now < deadline else {
                    return (FanReport(reason, details: "preflight={\(snapshot?.diagnostics ?? "no sample")}"), plan.mode)
                }
                message = "Waiting for fan speeds to settle…"
                try? await Task.sleep(for: .milliseconds(300))
            }
            if retrying, let snapshot, !snapshot.fansResponding {
                return (FanReport(.stalled, details: "preflight={\(snapshot.diagnostics)}"), plan.mode)
            }
            if state == .idle {
                state = .running
                message = "Checking both fans…"
            }
            // A mode switch can change the selection before the old helper session replies.
            let activeMode = plan.mode
            let report = await run(releaseOnly: releaseOnly)
            let next = state.afterRelease(report.reason, automatic: automatic)
            guard next != .off else { return (report, activeMode) }
            retry.begin(plan.mode)
            state = next
            switching = next == .running
        }
    }

    private var idleMessage: String {
        let curve = plan.curve
        if curve.points.last?.rpm == 0 { return "All points are at 0 RPM. macOS controls both fans." }
        if let limit = curve.idleThrough, let snapshot,
           curve.shouldIdle(at: snapshot.hottestProcessor, resuming: true) {
            return "Curve can resume at \(limit + FanCurve.resumeMargin)°C when macOS allows."
        }
        return FanStop.idle.message
    }

    @discardableResult
    private func scheduleRetry(after reason: FanStop) -> Date? {
        guard retry.canSchedule() else {
            state = .off
            message = "Manual ends before the next retry."
            return nil
        }
        state = .waiting
        if sleeping {
            message = "Retry paused until wake."
            return nil
        }
        let next = Date.now.addingTimeInterval(TimeInterval(FanRetry.interval.components.seconds))
        message = "\(reason.message) \(plan.mode.title) retry at \(next.formatted(date: .omitted, time: .standard)). Switch off to cancel."
        retry.schedule { [weak self] in
            guard let self, state == .waiting, !sleeping else { return }
            state = .running
            launch(releaseOnly: false, retrying: true)
        }
        return next
    }

    func willSleep() {
        sleeping = true
        guard enabled else { return }
        retry.cancel()
        if state != .waiting {
            state = .pausing
            interruption = .sleep
            link?.disconnect()
        }
    }

    func didWake() {
        sleeping = false
        if state == .waiting { scheduleRetry(after: .sleep) }
    }

    func showLog() {
        if !FileManager.default.fileExists(atPath: log.file.path) {
            logNotice = "No fan faults have been recorded."
        } else if !NSWorkspace.shared.open(log.file) {
            logNotice = "Couldn’t open the fan log."
        }
    }

    // The helper still receives every heartbeat. Only publish visible changes to the panel.
    func updateRunningMessage(for request: FanPlan, elapsed: Int) {
        let text: String
        if let duration = request.duration {
            let remaining = max(0, duration - elapsed)
            text = "\(request.mode.title) · \(remaining / 60)m \(remaining % 60)s remaining"
        } else {
            text = "\(request.mode.title) active"
        }
        if message != text { message = text }
    }

    private func run(releaseOnly: Bool) async -> FanReport {
        guard let channel = FanLink() else { return FanReport(.linkFailed) }
        link = channel
        defer { channel.disconnect(); link = nil }
        let request = plan
        let offset = retry.elapsed()
        if !releaseOnly, let duration = request.duration, offset >= duration { return FanReport(.finished) }
        let command: FanCommand = releaseOnly ? .restore(channel.id) : .start(channel.id, request.arguments, elapsed: offset)
        guard let call = try? FanRequest(command) else {
            helperReady = false
            return FanReport(.helperUnavailable)
        }
        defer { call.close() }
        var started = false
        var linkError: String?
        var stopping: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(6)
        while call.result == nil {
            let now = ContinuousClock.now
            if state == .running || state == .recovering {
                let timedOut = !channel.connected && now >= deadline
                if timedOut || !channel.pulse(plan: releaseOnly ? nil : plan) {
                    linkError = timedOut ? "connectionTimeout" : "sendFailed"
                    state = releaseOnly ? .stopping : .pausing
                    channel.disconnect()
                } else if channel.connected && !releaseOnly && request.mode != plan.mode {
                    // The helper acknowledges only after both fans have been released.
                    state = .switching
                    message = FanStop.switching.message
                }
            }
            if state == .stopping || state == .pausing || state == .switching {
                if stopping == nil { stopping = now }
                if let stopping, now >= stopping + .seconds(15) { break }
            } else if channel.connected && !releaseOnly,
                      let smc = SMCReader(), smc.mode(0) == 1, smc.mode(1) == 1 {
                started = true
                updateRunningMessage(for: request, elapsed: retry.elapsed(at: now))
            } else if channel.connected || started {
                let verifying = "Verifying fan modes…"
                if message != verifying { message = verifying }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        channel.disconnect()
        let report = FanReport.decode(call.result)
        let reason = report?.reason ?? .helperUnavailable
        if report == nil { helperReady = false }
        await refresh()
        let details = (linkError.map { "link=\($0) " } ?? "") + (report?.details ?? "no helper reply")
        if !automatic && (started || releaseOnly || report == nil || reason == .switching || reason == .idle) {
            return FanReport(.restoreFailed, details: "reasonBeforeRelease=\(reason.rawValue) \(details)")
        }
        if state == .stopping && reason != .restoreFailed { return FanReport(.stopped) }
        return FanReport(reason, details: details)
    }

    func stop(quitting: Bool = false) {
        guard busy else { return }
        retry.cancel()
        if quitting { log.flush() }
        interruption = nil
        if state == .waiting {
            state = .off
            message = "Retry cancelled."
            return
        }
        state = .stopping
        link?.disconnect()
        message = "Returning fans to macOS…"
    }
}
