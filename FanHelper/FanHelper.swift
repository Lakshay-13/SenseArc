import Foundation
import OSLog

// A separate process can still relinquish the fans if the control loop crashes.
// Its input is only a mask of fans to release, never a speed or an SMC key.
private final class GuardedWriter: FanWriter {
    let smc: SMCReader
    private let guardProcess = Process()
    private let pipe = Pipe()
    private var mask: UInt8 = 0

    init(smc: SMCReader) throws {
        self.smc = smc
        guardProcess.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        guardProcess.arguments = ["--watch"]
        guardProcess.standardInput = pipe
        try guardProcess.run()
    }

    func mode(_ index: Int) -> Int? { smc.mode(index) }
    func target(_ index: Int) -> Double? { smc.target(index) }

    func pulse() -> Bool {
        var byte = mask
        return guardProcess.isRunning && write(pipe.fileHandleForWriting.fileDescriptor, &byte, 1) == 1
    }

    func setManual(_ enabled: Bool, fan: Int) -> Bool {
        if enabled {
            mask |= 1 << fan
            guard pulse() else { return false }
        }
        return smc.setManual(enabled, fan: fan)
    }

    func setTarget(_ rpm: Int, fan: Int) -> Bool {
        pulse() && smc.setTarget(rpm, fan: fan)
    }

    func finish(remaining: Set<Int>) {
        mask = remaining.reduce(0) { $0 | (1 << $1) }
        _ = pulse()
        try? pipe.fileHandleForWriting.close()
        guardProcess.waitUntilExit()
    }

    static func watch() {
        var armed: UInt8 = 0
        var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while poll(&descriptor, 1, 4000) > 0 {
            var byte: UInt8 = 0
            guard read(STDIN_FILENO, &byte, 1) == 1, byte <= 3 else { break }
            armed = byte
        }
        guard armed != 0 else { return }
        FanReport.logger.error("Watchdog restoring automatic fan control after losing the helper")
        let fans = Set((0...1).filter { armed & (1 << $0) != 0 })
        for _ in 0..<3 {
            if let smc = SMCReader() {
                _ = FanSession.release(fans, writer: smc) { usleep(100_000) }
                return
            }
            usleep(150_000)
        }
    }
}

@main
final class FanHelper: NSObject, NSXPCListenerDelegate, FanServiceProtocol {
    private let requirement: String
    private let owner: uid_t

    init(requirement: String, owner: uid_t) {
        self.requirement = requirement
        self.owner = owner
    }

    static func main() {
        guard geteuid() == 0 else { exit(1) }
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--watch"] {
            GuardedWriter.watch()
            return
        }
        guard args.count == 3, args[0] == "--serve",
              let requirement = FanService.requirement(for: args[1]),
              let uid = uid_t(args[2]), uid > 0 else { exit(1) }
        let delegate = FanHelper(requirement: requirement, owner: uid)
        let listener = NSXPCListener(machServiceName: FanService.name)
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime((listener, delegate)) { dispatchMain() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == owner else { return false }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func perform(_ request: Data, reply: @escaping @Sendable (String) -> Void) {
        guard let peer = NSXPCConnection.current(), peer.effectiveUserIdentifier == owner,
              peer.processIdentifier > 1, let command = FanCommand.decode(request) else {
            reply(FanStop.refused.rawValue)
            return
        }
        let id: UUID
        let plan: FanPlan?
        let elapsed: Int
        switch command {
        case .ping:
            reply(FanService.ready)
            return
        case .restore(let token):
            id = token
            plan = nil
            elapsed = 0
        case .start(let token, let arguments, let offset):
            elapsed = offset
            guard let validated = FanPlan(arguments: arguments) else { reply(FanStop.refused.rawValue); return }
            id = token
            plan = validated
        }
        let pid = peer.processIdentifier, uid = owner
        Task {
            let result = await Self.execute(id: id, pid: pid, uid: uid, plan: plan, elapsed: elapsed)
            // A normal user stop also closes the link. Only the app knows who requested it.
            if result.reason.isFault && result.reason != .linkClosed {
                let mode = plan?.mode.title ?? "Restore"
                FanReport.logger.error("Fan fault mode=\(mode, privacy: .public) reason=\(result.reason.rawValue, privacy: .public) \(result.details, privacy: .private)")
            }
            reply(result.reply)
        }
    }

    private static func execute(id: UUID, pid: pid_t, uid: uid_t, plan: FanPlan?, elapsed: Int) async -> FanReport {
        guard let link = FanLink(id: id, appPID: pid, appUID: uid) else { return FanReport(.linkFailed) }
        // Keep the original lock name so SenseArc and an older DiskArc copy
        // cannot claim the same fans, even across fast user switching.
        let lock = open("/private/var/run/local.desktop.DiskArc.fans.lock",
                        O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return FanReport(.busy) }
        defer { close(lock) }
        if plan == nil {
            guard link.receive(timeout: 1500), link.receivedPlan == nil, let smc = SMCReader(),
                  smc.value("FNum") == 2, smc.value("Ftst") == 0 else { return FanReport(.unsupported) }
            let manual = Set((0...1).filter { smc.mode($0) == 1 })
            let restored = FanSession.release(manual, writer: smc) { usleep(100_000) }
            return FanReport(restored ? .finished : .restoreFailed)
        }
        guard let plan else { return FanReport(.refused) }
        return await run(plan: plan, link: link, offset: elapsed)
    }

    private static func run(plan: FanPlan, link: FanLink, offset: Int) async -> FanReport {
        guard let smc = SMCReader(), let writer = try? GuardedWriter(smc: smc) else { return FanReport(.unsupported) }
        let reader = SensorReader()
        var session = FanSession(plan: plan)
        let clock = ContinuousClock()
        let start = clock.now
        var last = start
        var lastPulse = start
        var pulseGap: Duration = .zero
        var lastSnapshot: FanSnapshot?
        var stop: FanStop
        do {
            while true {
                guard link.receive(timeout: 1500) else { throw link.receiveFailure ?? FanStop.linkClosed }
                let received = clock.now
                pulseGap = lastPulse.duration(to: received)
                lastPulse = received
                guard let current = link.receivedPlan else { throw FanStop.invalidHeartbeat }
                let reading = await reader.sample(includeCPUProbes: current.mode == .curve)
                let snapshot = try smc.snapshot(reading)
                lastSnapshot = snapshot
                let now = clock.now
                guard last.duration(to: now) < .seconds(2) else { throw FanStop.loopDelayed }
                guard writer.pulse() else { throw FanStop.watchdogLost }
                last = now
                let duration = start.duration(to: now).components
                let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                try session.update(snapshot, elapsed: elapsed + Double(offset), writer: writer, livePlan: current)
            }
        } catch let reason as FanStop {
            stop = reason
        } catch {
            stop = .refused
        }
        let ended = clock.now
        let released = session.restore(writer) {
            _ = writer.pulse()
            usleep(100_000)
        }
        writer.finish(remaining: session.owned)
        let details = "trigger=\(stop.rawValue) durationMs=\(start.duration(to: ended).logMilliseconds)"
            + " lastPulseGapMs=\(pulseGap.logMilliseconds) sincePulseMs=\(lastPulse.duration(to: ended).logMilliseconds)"
            + " released=\(released) lastSample={\(lastSnapshot?.diagnostics ?? "none")}"
        return FanReport(released ? stop : .restoreFailed, details: details)
    }
}
