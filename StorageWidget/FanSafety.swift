import Foundation

struct FanPlan: Equatable, Sendable {
    enum Mode: Int, CaseIterable, Sendable {
        case boost, manual, curve, check

        var title: String {
            switch self {
            case .boost: "Boost"
            case .manual: "Manual"
            case .curve: "Curve"
            case .check: "Test"
            }
        }
    }

    static let adjustableRPM = 1500...3000
    static let boostRPM = 5000
    static let testRPM = 2900
    var mode: Mode = .boost
    var first = 2500
    var second = 2500
    var start = 60
    var end = 85

    var allowedRPM: ClosedRange<Int> {
        switch mode {
        case .boost: Self.boostRPM...Self.boostRPM
        case .check: Self.testRPM...Self.testRPM
        case .manual, .curve: Self.adjustableRPM
        }
    }

    var duration: Int? {
        switch mode {
        case .boost: nil
        case .manual, .curve: 900
        case .check: 10
        }
    }

    var arguments: [Int] { [mode.rawValue, first, second, start, end] }

    init(mode: Mode = .boost) { self.mode = mode }

    init?(arguments: [Int]) {
        guard arguments.count == 5, let mode = Mode(rawValue: arguments[0]),
              Self.adjustableRPM.contains(arguments[1]), Self.adjustableRPM.contains(arguments[2]),
              (40...70).contains(arguments[3]), (75...90).contains(arguments[4]) else { return nil }
        self.mode = mode
        first = arguments[1]
        second = arguments[2]
        start = arguments[3]
        end = arguments[4]
    }

    func targets(at temperature: Double) -> [Int] {
        switch mode {
        case .boost, .check: return [allowedRPM.upperBound, allowedRPM.upperBound]
        case .manual: return [first, second]
        case .curve:
            let fraction = min(1, max(0, (temperature - Double(start)) / Double(end - start)))
            let rpm = 1800 + 50 * Int((24 * fraction).rounded())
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

    var valid: Bool {
        (500...3000).contains(minimum) && (3000...15000).contains(maximum)
            && maximum > minimum && (0...maximum + 150).contains(actual) && (0...maximum).contains(target)
    }
}

struct FanSnapshot: Sendable {
    let fans: [FanSample]
    let temperatures: [ThermalSource: Double]
    let nominal: Bool

    var hottestProcessor: Double { max(temperatures[.cpu] ?? 0, temperatures[.gpu] ?? 0) }

    // Conservative release thresholds for this feature, not component ratings.
    func validate() throws {
        guard fans.count == 2, fans.allSatisfy(\.valid) else { throw FanStop.unsupported }
        guard nominal else { throw FanStop.thermal }
        for (source, cutoff) in [(ThermalSource.cpu, 95.0), (.gpu, 88), (.pmic, 90), (.battery, 43), (.ssd, 70)] {
            guard let value = SensorReading.temperature(temperatures[source]) else { throw FanStop.missing }
            guard value < cutoff else { throw FanStop.thermal }
        }
    }
}

enum FanStop: String, Error, Sendable {
    case finished, stopped, unsupported, thermal, missing, busy, higher, refused, changed, stalled, restoreFailed

    var message: String {
        switch self {
        case .finished: "Session finished."
        case .stopped: "Session stopped."
        case .unsupported: "This Mac does not expose the required fan controls."
        case .thermal: "Cooling left to macOS due to heat or thermal pressure."
        case .missing: "A required sensor is unavailable."
        case .busy: "Another controller or the firmware has control."
        case .higher: "The fans already need more cooling than this setting allows."
        case .refused: "The controller rejected the request. SenseArc won’t force it."
        case .changed: "Fan control changed outside SenseArc."
        case .stalled: "The fans did not reach the requested speeds."
        case .restoreFailed: "Couldn’t verify automatic control. Check both fans and restart your Mac if needed."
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
    let plan: FanPlan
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
        let targets = plan.targets(at: snapshot.hottestProcessor)
        for (fan, rpm) in zip(snapshot.fans, targets) {
            guard (fan.minimum...fan.maximum).contains(Double(rpm)), plan.allowedRPM.contains(rpm) else {
                throw FanStop.unsupported
            }
            guard Double(rpm) >= max(fan.target, fan.actual) else { throw FanStop.higher }
        }
        return targets
    }

    mutating func update(_ snapshot: FanSnapshot, elapsed: Double, writer: FanWriter) throws {
        if let duration = plan.duration, elapsed >= Double(duration) { throw FanStop.finished }
        try snapshot.validate()
        let requested = plan.targets(at: snapshot.hottestProcessor)
        if owned.isEmpty {
            _ = try preflight(snapshot)
            baseline = snapshot.fans.map { Int(max($0.actual, $0.target, $0.minimum).rounded(.up)) }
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
            return
        }
        awaitingMode = false
        for fan in snapshot.fans {
            if plan.mode == .check && fan.actual >= 3000 { throw FanStop.higher }
            if fan.actual > Double(plan.allowedRPM.upperBound) + 100 { throw FanStop.higher }
        }
        if !applied.isEmpty {
            let confirmed = zip(snapshot.fans, applied).allSatisfy { abs($0.target - Double($1)) <= 1 }
            if !confirmed {
                guard awaitingTarget, elapsed - changedAt < 2 else { throw FanStop.refused }
                return
            }
            awaitingTarget = false
            if snapshot.fans.contains(where: { abs($0.actual - $0.target) > 250 }) {
                if elapsed - (offSpeedSince ?? elapsed) >= 6 { throw FanStop.stalled }
                if offSpeedSince == nil { offSpeedSince = elapsed }
            } else {
                offSpeedSince = nil
            }
        }
        let next = zip(requested, baseline).map(max)
        guard next != applied else { return }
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
        return FanSnapshot(fans: fans, temperatures: reading.temperatures,
                           nominal: ProcessInfo.processInfo.thermalState == .nominal)
        #else
        throw FanStop.unsupported
        #endif
    }
}
