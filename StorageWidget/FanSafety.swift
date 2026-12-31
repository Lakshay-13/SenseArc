import Foundation

struct FanPlan: Equatable, Sendable {
    enum Mode: Int, CaseIterable, Sendable {
        // Wire values shared with the helper. The retired Test mode used 3.
        case boost = 0, manual = 1, curve = 2

        var title: String {
            switch self {
            case .boost: "Boost"
            case .manual: "Manual"
            case .curve: "Curve"
            }
        }
    }

    static let adjustableRPM = 1350...5000
    static let rpmStep = 50
    static let boostRPM = 5300
    static let boostTargets = [boostRPM, secondRPM(for: boostRPM)]
    private static let adjustableRanges = [
        adjustableRPM,
        secondRPM(for: adjustableRPM.lowerBound)...secondRPM(for: adjustableRPM.upperBound)
    ]
    var mode: Mode = .boost
    var manualRPM = 2500
    var curve = FanCurve()

    // Match the whole-RPM targets observed in automatic mode on the 16-inch M3 Max.
    private static let secondPercent = 108
    static func secondRPM(for first: Int) -> Int { first * secondPercent / 100 }

    // Round the inverse up so Fan 2 never falls below its own floor.
    static func firstRPM(covering first: Int, andSecond second: Int) -> Int {
        max(first, (second * 100 + secondPercent - 1) / secondPercent)
    }

    static func permitsWrite(_ rpm: Int, fan: Int) -> Bool {
        adjustableRanges.indices.contains(fan)
            && (adjustableRanges[fan].contains(rpm) || boostTargets[fan] == rpm)
    }

    func allowedRPM(for fan: Int) -> ClosedRange<Int> {
        switch mode {
        case .boost: Self.boostTargets[fan]...Self.boostTargets[fan]
        case .manual, .curve: Self.adjustableRanges[fan]
        }
    }

    var duration: Int? {
        switch mode {
        case .boost, .curve: nil
        case .manual: 900
        }
    }

    var arguments: [Int] {
        switch mode {
        case .boost: [mode.rawValue]
        case .manual: [mode.rawValue, manualRPM]
        case .curve: [mode.rawValue] + curve.arguments
        }
    }

    init(mode: Mode = .boost) { self.mode = mode }

    init?(arguments: [Int]) {
        guard let raw = arguments.first, let mode = Mode(rawValue: raw) else { return nil }
        self.mode = mode
        switch mode {
        case .boost:
            guard arguments.count == 1 else { return nil }
        case .manual:
            guard arguments.count == 2, Self.adjustableRPM.contains(arguments[1]) else { return nil }
            manualRPM = arguments[1]
        case .curve:
            guard let curve = FanCurve(arguments: Array(arguments.dropFirst())) else { return nil }
            self.curve = curve
        }
    }

    func targets(at temperature: Double, minimumFirstRPM: Int = 0) -> [Int] {
        if mode == .boost { return Self.boostTargets }
        let requested = mode == .manual ? manualRPM : curve.rpm(at: temperature)
        // Zero is a preview of an automatic interval, never a manual motor target.
        if mode == .curve && requested == 0 { return [0, 0] }
        let first = max(minimumFirstRPM, requested)
        return [first, Self.secondRPM(for: first)]
    }
}

struct FanSample: Sendable {
    let mode: Int
    let minimum: Double
    let maximum: Double
    let actual: Double
    let target: Double

    private static let speedCheckCeiling = 3000.0
    var minimumRPM: Int { Int(minimum.rounded(.up)) }
    var parked: Bool { mode == 3 && target == 0 }
    var startingRPM: Int {
        // A fan coasting down from Boost can still be far above the new system target.
        // Always respect that target, without locking Curve to the previous high speed.
        let measured = actual <= Self.speedCheckCeiling ? actual : 0
        return Int(max(measured, target, minimum).rounded(.up))
    }

    func isSlow(for requested: Double) -> Bool {
        actual <= Self.speedCheckCeiling && requested - actual > 100
    }

    var valid: Bool {
        (500...3000).contains(minimum) && (3000...15000).contains(maximum)
            && maximum > minimum && (0...maximum + 150).contains(actual) && (0...maximum).contains(target)
    }
}

struct FanSnapshot: Sendable {
    let fans: [FanSample]
    let reading: SensorReading

    var minimumFirstRPM: Int {
        FanPlan.firstRPM(covering: fans[0].minimumRPM, andSecond: fans[1].minimumRPM)
    }

    var startingFirstRPM: Int {
        FanPlan.firstRPM(covering: fans[0].startingRPM, andSecond: fans[1].startingRPM)
    }

    var fansResponding: Bool {
        fans.count == 2 && fans.allSatisfy { $0.valid && !$0.isSlow(for: $0.target) }
    }

    var hottestProcessor: Double {
        max(reading.temperature(for: .cpu) ?? 0, reading.temperature(for: .gpu) ?? 0)
    }

    func validate() throws {
        guard fans.count == 2, fans.allSatisfy(\.valid) else { throw FanStop.unsupported }
        // Temperatures drive the curve. Only missing or invalid readings block control.
        for source in ThermalSource.allCases {
            guard SensorReading.temperature(reading.temperatures[source]) != nil else { throw FanStop.missing }
        }
    }
}

enum FanStop: String, Error, Sendable, Codable {
    case idle
    case finished, stopped, switching, unsupported, missing, busy, higher, settling, refused, changed, stalled, restoreFailed
    case heartbeatTimeout, linkClosed, invalidHeartbeat, loopDelayed, watchdogLost, helperUnavailable, linkFailed, sleep

    var message: String {
        switch self {
        case .finished: "Session finished."
        case .idle: "Curve is waiting for macOS to start the fans."
        case .stopped: "Session stopped."
        case .switching: "Switching modes…"
        case .unsupported: "This Mac does not expose the required fan controls."
        case .missing: "A required sensor is unavailable."
        case .busy: "Another controller or the firmware has control."
        case .higher: "macOS is requesting a higher fan speed than this setting."
        case .settling: "A fan is still spinning above the requested starting speed."
        case .refused: "The controller rejected the request. SenseArc won’t force it."
        case .changed: "Fan control changed outside SenseArc."
        case .stalled: "A fan is running more than 100 RPM below its target."
        case .restoreFailed: "Couldn’t verify automatic control. Check both fans and restart your Mac if needed."
        case .heartbeatTimeout: "The helper waited 1.5 seconds for an app heartbeat."
        case .linkClosed: "The fan control connection closed."
        case .invalidHeartbeat: "The helper received an invalid heartbeat."
        case .loopDelayed: "The helper went two seconds without completing a sensor check."
        case .watchdogLost: "The fan safety monitor stopped responding."
        case .helperUnavailable: "The fan helper is unavailable."
        case .linkFailed: "The app couldn’t reach the fan control connection."
        case .sleep: "The Mac went to sleep."
        }
    }
}

protocol FanWriter {
    func mode(_ index: Int) -> Int?
    func setManual(_ enabled: Bool, fan: Int) -> Bool
    func setTarget(_ rpm: Int, fan: Int) -> Bool
    func target(_ index: Int) -> Double?
}

// The helper owns only fans that were in automatic mode and that it attempted to claim.
// All exit paths, including a rejected second write, must release the first fan.
struct FanSession {
    private(set) var plan: FanPlan
    private(set) var owned = Set<Int>()
    private(set) var applied: [Int] = []
    private var baseline = 0
    private var changedAt = 0.0
    private var awaitingMode = false
    private var awaitingTarget = false
    private var slowSince: [Double?] = [nil, nil]
    private var lowerRequestSince: Double?

    init(plan: FanPlan) { self.plan = plan }

    func preflight(_ snapshot: FanSnapshot, resuming: Bool = false) throws -> [Int] {
        guard FanPlan(arguments: plan.arguments) != nil else { throw FanStop.unsupported }
        try snapshot.validate()
        if plan.mode == .curve, snapshot.fans.allSatisfy({ $0.mode == 0 || $0.parked }),
           snapshot.fans.contains(where: \.parked) || plan.curve.shouldIdle(at: snapshot.hottestProcessor, resuming: resuming) {
            throw FanStop.idle
        }
        guard snapshot.fans.allSatisfy({ $0.mode == 0 }) else { throw FanStop.busy }
        let requested = plan.targets(at: snapshot.hottestProcessor, minimumFirstRPM: snapshot.minimumFirstRPM)
        for (fan, rpm) in zip(snapshot.fans, requested) where fan.startingRPM > rpm {
            guard fan.target <= Double(rpm) else { throw FanStop.higher }
            // Retain small positive deviations in the starting floor, not as cooling faults.
            guard fan.startingRPM - rpm <= 250 else { throw FanStop.settling }
        }
        let targets = try checkedTargets(snapshot, floor: snapshot.startingFirstRPM)
        if resuming && !snapshot.fansResponding { throw FanStop.stalled }
        return targets
    }

    private func checkedTargets(_ snapshot: FanSnapshot, floor: Int) throws -> [Int] {
        let targets = plan.targets(at: snapshot.hottestProcessor, minimumFirstRPM: floor)
        for (i, fan) in snapshot.fans.enumerated() {
            guard (fan.minimum...fan.maximum).contains(Double(targets[i])),
                  plan.allowedRPM(for: i).contains(targets[i]) else { throw FanStop.unsupported }
        }
        return targets
    }

    mutating func update(_ snapshot: FanSnapshot, elapsed: Double, writer: FanWriter,
                         livePlan: FanPlan? = nil) throws {
        if let duration = plan.duration, elapsed >= Double(duration) { throw FanStop.finished }
        try snapshot.validate()
        let switching = livePlan.map { $0.mode != plan.mode } ?? false
        let editedCurve = livePlan.map { $0.curve != plan.curve } ?? false
        if let livePlan, livePlan != plan {
            guard FanPlan(arguments: livePlan.arguments) != nil else { throw FanStop.refused }
            if !switching { plan = livePlan }
        }
        if owned.isEmpty {
            guard !switching else { throw FanStop.switching }
            _ = try preflight(snapshot)
            baseline = snapshot.startingFirstRPM
            for i in snapshot.fans.indices {
                guard writer.mode(i) == 0 else { throw FanStop.changed }
                owned.insert(i)
                guard writer.setManual(true, fan: i) else { throw FanStop.refused }
            }
            awaitingMode = true
            changedAt = elapsed
        }

        // AppleSMC may acknowledge a write before it is visible on reads. Keep
        // checking the heartbeat and temperatures while awaiting confirmation.
        let modes = snapshot.fans.indices.map(writer.mode)
        if !modes.allSatisfy({ $0 == 1 }) {
            if plan.mode == .curve, !switching, snapshot.fans.contains(where: \.parked),
               snapshot.fans.allSatisfy({ $0.mode == 0 || $0.mode == 1 || $0.parked }),
               modes == snapshot.fans.map(\.mode) { throw FanStop.idle }
            guard awaitingMode, elapsed - changedAt < 2,
                  modes.allSatisfy({ $0 == 0 || $0 == 1 }) else { throw FanStop.changed }
            if switching { throw FanStop.switching }
            return
        }
        awaitingMode = false
        if !applied.isEmpty {
            let confirmed = zip(snapshot.fans, applied).allSatisfy { abs($0.target - Double($1)) <= 1 }
            if !confirmed {
                guard awaitingTarget, elapsed - changedAt < 2 else { throw FanStop.refused }
                if switching { throw FanStop.switching }
                return
            }
            awaitingTarget = false
            // Track each motor separately. A fast fan cannot mask a slow one or
            // contribute time to the other fan's six-second shortfall.
            for (i, fan) in snapshot.fans.enumerated() {
                if fan.isSlow(for: Double(applied[i])) {
                    let since = slowSince[i] ?? elapsed
                    if elapsed - since >= 6 { throw FanStop.stalled }
                    slowSince[i] = since
                } else {
                    slowSince[i] = nil
                }
            }
        }
        // An explicit switch cannot override a simultaneous safety failure.
        if switching { throw FanStop.switching }
        if plan.mode == .curve, plan.curve.shouldIdle(at: snapshot.hottestProcessor, resuming: false) {
            throw FanStop.idle
        }
        let next = try checkedTargets(snapshot, floor: baseline)
        // React immediately to heat and user edits. Require a continuous lower
        // request before slowing down so a brief temperature dip cannot cause hunting.
        if plan.mode == .curve, !editedCurve, let previous = applied.first, next[0] < previous {
            let since = lowerRequestSince ?? elapsed
            lowerRequestSince = since
            guard elapsed - since >= 2 else { return }
        }
        lowerRequestSince = nil
        guard next != applied else { return }
        for i in next.indices {
            if applied.isEmpty {
                guard let current = writer.target(i), current <= Double(next[i]) else { throw FanStop.higher }
            }
            guard writer.mode(i) == 1,
                  writer.setTarget(next[i], fan: i) else { throw FanStop.refused }
        }
        for (i, fan) in snapshot.fans.enumerated() {
            slowSince[i] = fan.isSlow(for: Double(next[i])) ? (slowSince[i] ?? elapsed) : nil
        }
        applied = next
        awaitingTarget = true
        changedAt = elapsed
    }

    mutating func restore(_ writer: FanWriter, pause: () -> Void) -> Bool {
        if Self.release(owned, writer: writer, pause: pause) { owned.removeAll() }
        return owned.isEmpty
    }

    // Never disarm on a single automatic read. Even if the last mode read was
    // still 0, explicitly cancel every attempted claim and watch for late writes.
    static func release(_ fans: Set<Int>, writer: FanWriter, pause: () -> Void) -> Bool {
        guard !fans.isEmpty else { return true }
        let indices = fans.sorted()
        var lastAttempt = [Int: Int]()
        var attempts = [Int: Int]()
        var stable = 0
        for tick in 0...55 {
            if tick > 0 { pause() }
            var automatic = true
            for i in indices {
                let mode = writer.mode(i)
                if mode == 3 { continue }
                if tick == 0 || (mode != 0 && tick - lastAttempt[i, default: -10] >= 10 && attempts[i, default: 0] < 3) {
                    _ = writer.setManual(false, fan: i)
                    lastAttempt[i] = tick
                    attempts[i, default: 0] += 1
                    automatic = false
                }
                if mode != 0 { automatic = false }
            }
            stable = automatic ? stable + 1 : 0
            if tick >= 30 && stable >= 15 { return true }
        }
        return false
    }
}

extension SMCReader {
    func mode(_ index: Int) -> Int? {
        guard let raw = value("F\(index)Md"), [0, 1, 3].contains(raw) else { return nil }
        return Int(raw)
    }

    func target(_ index: Int) -> Double? { value("F\(index)Tg") }

    func snapshot(_ reading: SensorReading) throws -> FanSnapshot {
        #if arch(arm64)
        guard value("FNum") == 2, value("Ftst") == 0 else { throw FanStop.unsupported }
        let fans = try (0...1).map { i -> FanSample in
            guard supportsFanKey("F\(i)Md", type: "ui8 ", size: 1),
                  supportsFanKey("F\(i)Tg", type: "flt ", size: 4),
                  let state = mode(i), let low = value("F\(i)Mn"), let high = value("F\(i)Mx"),
                  let actual = value("F\(i)Ac"), let target = target(i) else { throw FanStop.unsupported }
            return FanSample(mode: state, minimum: low, maximum: high, actual: actual, target: target)
        }
        guard fans.allSatisfy(\.valid) else { throw FanStop.missing }
        return FanSnapshot(fans: fans, reading: reading)
        #else
        throw FanStop.unsupported
        #endif
    }
}
