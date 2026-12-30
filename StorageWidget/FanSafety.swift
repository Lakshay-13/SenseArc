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

    static let adjustableRPM = 1000...5000
    static let rpmStep = 50
    static let boostRPM = 5300
    var mode: Mode = .boost
    var first = 2500
    var second = 2500
    var curve = FanCurve()

    var allowedRPM: ClosedRange<Int> {
        switch mode {
        case .boost: Self.boostRPM...Self.boostRPM
        case .manual, .curve: Self.adjustableRPM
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
        case .manual: [mode.rawValue, first, second]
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
            guard arguments.count == 3, Self.adjustableRPM.contains(arguments[1]),
                  Self.adjustableRPM.contains(arguments[2]) else { return nil }
            first = arguments[1]
            second = arguments[2]
        case .curve:
            guard let curve = FanCurve(arguments: Array(arguments.dropFirst())) else { return nil }
            self.curve = curve
        }
    }

    func targets(at temperature: Double) -> [Int] {
        switch mode {
        case .boost: return [Self.boostRPM, Self.boostRPM]
        case .manual: return [first, second]
        case .curve:
            let rpm = curve.rpm(at: temperature)
            return [rpm, rpm]
        }
    }
}

struct FanSample: Sendable {
    let mode: Int
    let minimum: Double
    let maximum: Double
    let actual: Double
    let target: Double

    var minimumRPM: Int { Int(minimum.rounded(.up)) }
    var startingRPM: Int { Int(max(actual, target, minimum).rounded(.up)) }

    var valid: Bool {
        (500...3000).contains(minimum) && (3000...15000).contains(maximum)
            && maximum > minimum && (0...maximum + 150).contains(actual) && (0...maximum).contains(target)
    }
}

struct FanSnapshot: Sendable {
    let fans: [FanSample]
    let reading: SensorReading

    var fansResponding: Bool {
        fans.count == 2 && fans.allSatisfy { $0.valid && abs($0.actual - $0.target) <= 250 }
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
    case finished, stopped, switching, unsupported, missing, busy, higher, refused, changed, stalled, restoreFailed
    case heartbeatTimeout, linkClosed, invalidHeartbeat, loopDelayed, watchdogLost, helperUnavailable, linkFailed, sleep

    var message: String {
        switch self {
        case .finished: "Session finished."
        case .stopped: "Session stopped."
        case .switching: "Switching modes…"
        case .unsupported: "This Mac does not expose the required fan controls."
        case .missing: "A required sensor is unavailable."
        case .busy: "Another controller or the firmware has control."
        case .higher: "The fans already need more cooling than this setting allows."
        case .refused: "The controller rejected the request. SenseArc won’t force it."
        case .changed: "Fan control changed outside SenseArc."
        case .stalled: "The fans did not reach the requested speeds."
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
    private var baseline: [Int] = []
    private var changedAt = 0.0
    private var awaitingMode = false
    private var awaitingTarget = false
    private var offSpeedSince: Double?

    init(plan: FanPlan) { self.plan = plan }

    func preflight(_ snapshot: FanSnapshot) throws -> [Int] {
        guard FanPlan(arguments: plan.arguments) != nil else { throw FanStop.unsupported }
        try snapshot.validate()
        guard snapshot.fans.allSatisfy({ $0.mode == 0 }) else { throw FanStop.busy }
        let requested = plan.targets(at: snapshot.hottestProcessor)
        let targets = zip(snapshot.fans, requested).map { fan, rpm in
            let target = max(fan.minimumRPM, rpm)
            // At the hardware minimum the tachometer can read a few RPM high.
            // Keep that measured speed without overriding a higher system target.
            if target == fan.minimumRPM, fan.target <= Double(target),
               fan.startingRPM - target <= FanPlan.rpmStep {
                return fan.startingRPM
            }
            return target
        }
        for (fan, rpm) in zip(snapshot.fans, targets) {
            guard (fan.minimum...fan.maximum).contains(Double(rpm)), plan.allowedRPM.contains(rpm) else {
                throw FanStop.unsupported
            }
            guard Double(rpm) >= max(fan.target, fan.actual) else { throw FanStop.higher }
        }
        return targets
    }

    mutating func update(_ snapshot: FanSnapshot, elapsed: Double, writer: FanWriter,
                         livePlan: FanPlan? = nil) throws {
        if let duration = plan.duration, elapsed >= Double(duration) { throw FanStop.finished }
        try snapshot.validate()
        let switching = livePlan.map { $0.mode != plan.mode } ?? false
        if let livePlan, livePlan != plan {
            guard FanPlan(arguments: livePlan.arguments) != nil else { throw FanStop.refused }
            if !switching { plan = livePlan }
        }
        let requested = plan.targets(at: snapshot.hottestProcessor)
        if owned.isEmpty {
            guard !switching else { throw FanStop.switching }
            _ = try preflight(snapshot)
            baseline = snapshot.fans.map(\.startingRPM)
            for i in requested.indices {
                guard writer.mode(i) == 0 else { throw FanStop.changed }
                owned.insert(i)
                guard writer.setManual(true, fan: i) else { throw FanStop.refused }
            }
            awaitingMode = true
            changedAt = elapsed
        }

        // AppleSMC may acknowledge a write before it is visible on reads. Keep
        // checking the heartbeat and temperatures while awaiting confirmation.
        let modes = requested.indices.map(writer.mode)
        if !modes.allSatisfy({ $0 == 1 }) {
            guard awaitingMode, elapsed - changedAt < 2,
                  modes.allSatisfy({ $0 == 0 || $0 == 1 }) else { throw FanStop.changed }
            if switching { throw FanStop.switching }
            return
        }
        awaitingMode = false
        for fan in snapshot.fans {
            if fan.actual > Double(plan.allowedRPM.upperBound) + 100 { throw FanStop.higher }
        }
        if !applied.isEmpty {
            let confirmed = zip(snapshot.fans, applied).allSatisfy { abs($0.target - Double($1)) <= 1 }
            if !confirmed {
                guard awaitingTarget, elapsed - changedAt < 2 else { throw FanStop.refused }
                if switching { throw FanStop.switching }
                return
            }
            awaitingTarget = false
            if !snapshot.fansResponding {
                if elapsed - (offSpeedSince ?? elapsed) >= 6 { throw FanStop.stalled }
                if offSpeedSince == nil { offSpeedSince = elapsed }
            } else {
                offSpeedSince = nil
            }
        }
        // An explicit switch cannot override a simultaneous safety failure.
        if switching { throw FanStop.switching }
        let next = zip(requested, baseline).map(max)
        guard next != applied else { return }
        for (fan, rpm) in zip(snapshot.fans, next) {
            guard (fan.minimum...fan.maximum).contains(Double(rpm)) else { throw FanStop.unsupported }
        }
        for i in next.indices {
            if applied.isEmpty {
                guard let current = writer.target(i), current <= Double(next[i]) else { throw FanStop.higher }
            }
            guard plan.allowedRPM.contains(next[i]), writer.mode(i) == 1,
                  writer.setTarget(next[i], fan: i) else { throw FanStop.refused }
        }
        if applied.isEmpty { offSpeedSince = elapsed }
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
