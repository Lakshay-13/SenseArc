import Foundation
import IOKit
import IOKit.hidsystem

enum ThermalSource: String, CaseIterable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case pmic = "PMIC"
    case battery = "Battery"
    case ssd = "SSD"

    // PMIC is still required by fan control, but isn't a widget row.
    static let displayed: [Self] = [.cpu, .gpu, .battery, .ssd]

    // Display scales only. These are not hardware limits or alarms.
    var scale: ClosedRange<Double> {
        switch self {
        case .battery, .ssd: 20...80
        case .cpu, .gpu, .pmic: 20...100
        }
    }

    func fraction(_ temperature: Double) -> Double {
        let range = scale
        // Equal whole-degree labels on Battery and SSD should give identical bars.
        let value = self == .battery || self == .ssd ? temperature.rounded() : temperature
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var detail: String {
        switch self {
        case .cpu: "CPU die temperature"
        case .gpu: "Average of active GPU sensors"
        case .battery: "Battery temperature"
        case .pmic: "Power management IC · hottest reported PMU die sensor"
        case .ssd: "Internal SSD · NAND flash temperature"
        }
    }
}

struct SystemPower: Equatable, Sendable {
    static let barMaximum = 150
    let watts: Double

    init?(_ watts: Double?) {
        // A powered-on Mac can report zero when PSTR is unavailable.
        guard let watts, watts > 0, watts < 10_000 else { return nil }
        self.watts = watts
    }

    var label: String { watts < 1 ? "<1 W" : "\(Int(watts.rounded())) W" }
    var fraction: Double { min(watts / Double(Self.barMaximum), 1) }
}

struct CPUProbeSummary: Equatable, Sendable {
    let average: Double
    let highest: Double

    // Uppercase suffixes can describe unrelated sensors, including storage.
    static func isProbeKey(_ key: String) -> Bool {
        guard key.utf8.count == 4, key.hasPrefix("ftP") || key.hasPrefix("ftE"),
              let index = key.last, index.isASCII else { return false }
        return index.isNumber || index.isLowercase
    }

    init?(_ samples: [Double]) {
        let valid = samples.compactMap(SensorReading.temperature)
        guard valid.count >= 2, let highest = valid.max() else { return nil }
        average = valid.reduce(0, +) / Double(valid.count)
        self.highest = highest
    }
}

struct SensorReading: Equatable, Sendable {
    var fans: [Int?] = []
    var temperatures: [ThermalSource: Double] = [:]
    var cpuProbes: CPUProbeSummary?
    var systemPower: SystemPower?

    // The widget and Curve share this selection. Keep the raw die reading for validation.
    func temperature(for source: ThermalSource) -> Double? {
        if source == .cpu, let cpuProbes { return cpuProbes.average }
        return temperatures[source]
    }

    static func rpm(_ value: Double?) -> Int? {
        guard let value, (0...30_000).contains(value) else { return nil }
        return Int(value.rounded())
    }

    static func temperature(_ value: Double?) -> Double? {
        guard let value, (10...130).contains(value) else { return nil }
        return value
    }

    static func mean(_ values: [Double]) -> Double? {
        let valid = values.compactMap(temperature)
        return valid.isEmpty ? nil : valid.reduce(0, +) / Double(valid.count)
    }

    static func animationSpeed(rpm: Int?) -> Double {
        // Slow the visual rotation down 50x so the blades remain distinguishable.
        min(3, Double(max(0, rpm ?? 0)) / 3000)
    }
}

// Serialize device reads off the main actor. A new session discovers keys only once.
actor SensorReader {
    private var cpuKeys: [String]?
    private var gpuKeys: [String]?
    private lazy var hid = HIDTemperatureReader()

    func sample(includeCPUProbes: Bool, forWidget: Bool = false) -> SensorReading {
        var reading = SensorReading()
        if let smc = SMCReader() {
            if forWidget { reading.systemPower = SystemPower(smc.value("PSTR")) }
            let count = smc.value("FNum").map { Int(min(2, max(0, $0))) } ?? 2
            reading.fans = (0..<count).map { SensorReading.rpm(smc.value("F\($0)Ac")) }
            reading.temperatures[.battery] = SensorReading.temperature(smc.value("TB0T"))
            #if arch(arm64)
            reading.temperatures[.cpu] = SensorReading.temperature(smc.value("TCMb"))
            if includeCPUProbes {
                if cpuKeys == nil {
                    let keys = smc.keys(prefix: "ftP") + smc.keys(prefix: "ftE")
                    cpuKeys = keys.filter(CPUProbeSummary.isProbeKey)
                }
                reading.cpuProbes = CPUProbeSummary((cpuKeys ?? []).compactMap(smc.value))
            }
            reading.temperatures[.ssd] = SensorReading.temperature(smc.value("TH0x"))
            if gpuKeys == nil {
                let keys = smc.keys(prefix: "Tg")
                if !keys.isEmpty { gpuKeys = keys }
            }
            reading.temperatures[.gpu] = SensorReading.mean((gpuKeys ?? []).compactMap(smc.value))
            #else
            reading.temperatures[.cpu] = SensorReading.temperature(smc.value("TC0D") ?? smc.value("TC0P"))
            reading.temperatures[.gpu] = SensorReading.temperature(smc.value("TG0D") ?? smc.value("TG0P"))
            #endif
        }
        if !forWidget {
            reading.temperatures[.pmic] = hid?.hottestTemperature(prefix: "PMU tdie")
        }
        if reading.temperatures[.ssd] == nil {
            reading.temperatures[.ssd] = hid?.hottestTemperature(prefix: "NAND CH")
        }
        return reading
    }
}

// The widget only reads AppleSMC. Only the separate, short-lived fan tool can write.
final class SMCReader {
    private enum Command: UInt8 {
        case read = 5, keyAtIndex = 8, info = 9
        #if FAN_HELPER
        case write = 6
        #endif
    }
    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    private func request(_ command: Command, key: String = "", size: UInt8 = 0, index: UInt32 = 0, payload: [UInt8] = []) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: 80)
        var output = input
        if command != .keyAtIndex {
            guard key.utf8.count == 4 else { return nil }
            input.replaceSubrange(0..<4, with: key.utf8.reversed())
        }
        input[28] = size
        input[42] = command.rawValue
        #if FAN_HELPER
        if command == .write {
            guard payload.count == Int(size), size == 1 || size == 4 else { return nil }
            input.replaceSubrange(48..<(48 + payload.count), with: payload)
        }
        #endif
        input.withUnsafeMutableBytes { $0.storeBytes(of: index.littleEndian, toByteOffset: 44, as: UInt32.self) }
        var length = output.count
        let result = IOConnectCallStructMethod(connection, 2, &input, input.count, &output, &length)
        guard result == KERN_SUCCESS, length == output.count, output[40] == 0 else { return nil }
        return output
    }

    func supportsFanKey(_ key: String, type: String, size: UInt8) -> Bool {
        guard let info = request(.info, key: key), info[28] == size,
              info[29...31].allSatisfy({ $0 == 0 }), info[36] & 0x40 != 0 else { return false }
        return String(decoding: info[32..<36].reversed(), as: UTF8.self) == type
    }

    func value(_ key: String) -> Double? {
        guard let info = request(.info, key: key), (1...4).contains(info[28]),
              info[29...31].allSatisfy({ $0 == 0 }),
              let packet = request(.read, key: key, size: info[28]) else { return nil }
        let type = String(decoding: info[32..<36].reversed(), as: UTF8.self)
        return Self.decode(type, bytes: Array(packet[48..<(48 + Int(info[28]))]))
    }

    static func decode(_ type: String, bytes: [UInt8]) -> Double? {
        switch (type, bytes.count) {
        case ("flt ", 4):
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let value = Float(bitPattern: UInt32(littleEndian: bits))
            return value.isFinite ? Double(value) : nil
        case ("fpe2", 2): return Double(Int(bytes[0]) * 256 + Int(bytes[1])) / 4
        case ("sp78", 2): return Double(Int8(bitPattern: bytes[0])) + Double(bytes[1]) / 256
        case ("ui8 ", 1): return Double(bytes[0])
        case ("ui32", 4): return Double(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default: return nil
        }
    }

    // Apple Silicon's key index is sorted. Find the first match without scanning every key.
    func keys(prefix: String) -> [String] {
        guard let count = value("#KEY"), (1...16384).contains(count) else { return [] }
        func name(_ index: Int) -> String? {
            guard let packet = request(.keyAtIndex, index: UInt32(index)) else { return nil }
            return String(decoding: packet[0..<4].reversed(), as: UTF8.self)
        }
        var low = 0, high = Int(count)
        while low < high {
            let mid = (low + high) / 2
            guard let key = name(mid) else { return [] }
            if key < prefix { low = mid + 1 } else { high = mid }
        }
        var matches: [String] = []
        for index in low..<min(Int(count), low + 128) {
            guard let key = name(index), key.hasPrefix(prefix) else { break }
            matches.append(key)
        }
        return matches
    }
}

// Resolve optional HID functions at runtime so SMC readings work without them.
private struct HIDTemperatureReader {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<IOHIDEventSystemClient>?
    private typealias Match = @convention(c) (IOHIDEventSystemClient, CFDictionary) -> Int32
    private typealias CopyEvent = @convention(c) (IOHIDServiceClient, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, UInt32) -> Double

    private let client: IOHIDEventSystemClient
    private let copyEvent: CopyEvent
    private let floatValue: FloatValue

    init?() {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let create = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let match = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copy = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let float = dlsym(handle, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: Create.self)(nil)?.takeRetainedValue() else { return nil }
        self.client = client
        self.copyEvent = unsafeBitCast(copy, to: CopyEvent.self)
        self.floatValue = unsafeBitCast(float, to: FloatValue.self)
        let filter = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = unsafeBitCast(match, to: Match.self)(client, filter)
    }

    func hottestTemperature(prefix: String) -> Double? {
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return nil }
        let temperatureEvent: Int64 = 15
        return services.compactMap { service -> Double? in
            guard let name = IOHIDServiceClientCopyProperty(service, "Product" as CFString) as? String,
                  name.hasPrefix(prefix),
                  let event = copyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            return SensorReading.temperature(floatValue(event, UInt32(temperatureEvent) << 16))
        }.max()
    }
}

#if FAN_HELPER
extension SMCReader: FanWriter {
    func setManual(_ enabled: Bool, fan: Int) -> Bool {
        guard geteuid() == 0, (0...1).contains(fan) else { return false }
        let key = "F\(fan)Md"
        guard supportsFanKey(key, type: "ui8 ", size: 1) else { return false }
        return request(.write, key: key, size: 1, payload: [enabled ? 1 : 0]) != nil
    }

    func setTarget(_ rpm: Int, fan: Int) -> Bool {
        guard geteuid() == 0, FanPlan.permitsWrite(rpm, fan: fan),
              mode(fan) == 1, let low = value("F\(fan)Mn"), let high = value("F\(fan)Mx"),
              low <= Double(rpm), Double(rpm) <= high else { return false }
        let key = "F\(fan)Tg"
        guard supportsFanKey(key, type: "flt ", size: 4) else { return false }
        let bytes = withUnsafeBytes(of: Float(rpm).bitPattern.littleEndian) { Array($0) }
        return request(.write, key: key, size: 4, payload: bytes) != nil
    }
}
#endif
