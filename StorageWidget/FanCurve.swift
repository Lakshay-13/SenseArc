import Foundation

// The editor and the privileged helper both require nondecreasing fan speed.
struct FanCurve: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let temperature: Int
        let rpm: Int
    }

    static let temperatures = 40...90
    static let pointCount = 2...8
    static let spacing = 2
    static let rpmStep = 50
    private(set) var points: [Point]

    init() {
        points = [
            Point(temperature: 60, rpm: 1800), Point(temperature: 65, rpm: 2050),
            Point(temperature: 70, rpm: 2300), Point(temperature: 75, rpm: 2500),
            Point(temperature: 80, rpm: 2750), Point(temperature: 85, rpm: 3000)
        ]
    }

    var arguments: [Int] { points.flatMap { [$0.temperature, $0.rpm] } }

    init?(arguments: [Int]) {
        guard arguments.count.isMultiple(of: 2), Self.pointCount.contains(arguments.count / 2) else { return nil }
        points = []
        for i in stride(from: 0, to: arguments.count, by: 2) {
            let point = Point(temperature: arguments[i], rpm: arguments[i + 1])
            guard Self.temperatures.contains(point.temperature), FanPlan.adjustableRPM.contains(point.rpm),
                  point.rpm.isMultiple(of: Self.rpmStep) else { return nil }
            if let last = points.last {
                guard point.temperature >= last.temperature + Self.spacing, point.rpm >= last.rpm else { return nil }
            }
            points.append(point)
        }
    }

    func rpm(at temperature: Double) -> Int {
        let first = points[0]
        guard temperature > Double(first.temperature) else { return first.rpm }
        for (left, right) in zip(points, points.dropFirst()) where temperature <= Double(right.temperature) {
            let fraction = (temperature - Double(left.temperature)) / Double(right.temperature - left.temperature)
            let value = Double(left.rpm) + fraction * Double(right.rpm - left.rpm)
            return Int((value / Double(Self.rpmStep)).rounded()) * Self.rpmStep
        }
        return points[points.count - 1].rpm
    }

    func temperatureRange(at i: Int) -> ClosedRange<Int> {
        let low = i == 0 ? Self.temperatures.lowerBound : points[i - 1].temperature + Self.spacing
        let high = i == points.count - 1 ? Self.temperatures.upperBound : points[i + 1].temperature - Self.spacing
        return low...high
    }

    func rpmRange(at i: Int) -> ClosedRange<Int> {
        let low = i == 0 ? FanPlan.adjustableRPM.lowerBound : points[i - 1].rpm
        let high = i == points.count - 1 ? FanPlan.adjustableRPM.upperBound : points[i + 1].rpm
        return low...high
    }

    mutating func move(_ i: Int, temperature: Int, rpm: Int) {
        guard points.indices.contains(i) else { return }
        let x = temperatureRange(at: i)
        let y = rpmRange(at: i)
        let speed = min(y.upperBound, max(y.lowerBound, rpm))
        let snapped = (speed + Self.rpmStep / 2) / Self.rpmStep * Self.rpmStep
        points[i] = Point(temperature: min(x.upperBound, max(x.lowerBound, temperature)), rpm: snapped)
    }

    // Prefer the segment after the selected point. If it's too tight,
    // use the nearest open gap, then extend the curve at either end.
    mutating func insert(after selected: Int) -> Int? {
        guard points.count < Self.pointCount.upperBound, points.indices.contains(selected) else { return nil }
        let gaps = points.indices.dropLast().filter {
            points[$0 + 1].temperature - points[$0].temperature >= 2 * Self.spacing
        }
        let index: Int
        let temperature: Int
        if let left = gaps.min(by: { abs($0 - selected) < abs($1 - selected) }) {
            index = left + 1
            temperature = (points[left].temperature + points[index].temperature) / 2
        } else if points[0].temperature >= Self.temperatures.lowerBound + Self.spacing {
            index = 0
            temperature = max(Self.temperatures.lowerBound, points[0].temperature - 5)
        } else {
            index = points.count
            temperature = min(Self.temperatures.upperBound, points[index - 1].temperature + 5)
        }
        let point = Point(temperature: temperature, rpm: rpm(at: Double(temperature)))
        points.insert(point, at: index)
        return index
    }

    mutating func remove(at index: Int) {
        guard points.count > Self.pointCount.lowerBound, points.indices.contains(index) else { return }
        points.remove(at: index)
    }
}
