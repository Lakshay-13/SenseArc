import Foundation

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
struct FanHelper {
    static func main() async {
        guard geteuid() == 0 else { exit(1) }
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--watch"] {
            GuardedWriter.watch()
            return
        }
        guard args.count == 8 || (args.count == 4 && args.last == "release"), let id = UUID(uuidString: args[0]),
              let pid = pid_t(args[1]), pid > 1, let uid = uid_t(args[2]), uid > 0,
              let link = FanLink(id: id, appPID: pid, appUID: uid) else {
            print(FanStop.stopped.rawValue)
            return
        }
        // Only one session can own the controller, even across fast user switching.
        let lock = open("/private/var/run/local.desktop.DiskArc.fans.lock",
                        O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { print(FanStop.busy.rawValue); return }
        defer { close(lock) }
        if args.last == "release", args.count == 4 {
            guard link.receive(timeout: 1500), let smc = SMCReader(),
                  smc.value("FNum") == 2, smc.value("Ftst") == 0 else { print(FanStop.unsupported.rawValue); return }
            let manual = Set((0...1).filter { smc.mode($0) == 1 })
            let restored = FanSession.release(manual, writer: smc) { usleep(100_000) }
            print((restored ? FanStop.finished : .restoreFailed).rawValue)
        } else if let plan = FanPlan(arguments: args.dropFirst(3).compactMap({ Int($0) })) {
            print(await run(plan: plan, link: link).rawValue)
        }
    }

    private static func run(plan: FanPlan, link: FanLink) async -> FanStop {
        guard let smc = SMCReader(), let writer = try? GuardedWriter(smc: smc) else { return .unsupported }
        let reader = SensorReader()
        var session = FanSession(plan: plan)
        let clock = ContinuousClock()
        let start = clock.now
        var last = start
        var stop = FanStop.stopped
        do {
            while link.receive(timeout: 1500) {
                let reading = await reader.sample()
                let snapshot = try smc.snapshot(reading)
                let now = clock.now
                guard last.duration(to: now) < .seconds(2), writer.pulse() else { break }
                last = now
                let duration = start.duration(to: now).components
                let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                try session.update(snapshot, elapsed: elapsed, writer: writer)
            }
        } catch let reason as FanStop {
            stop = reason
        } catch {
            stop = .refused
        }
        let released = session.restore(writer) {
            _ = writer.pulse()
            usleep(100_000)
        }
        writer.finish(remaining: session.owned)
        guard released else { return .restoreFailed }
        return stop
    }
}
