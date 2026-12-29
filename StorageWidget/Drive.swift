import Foundation

enum DriveLocation: Sendable {
    case internalDrive
    case externalDrive
    case unknown

    var label: String {
        switch self {
        case .internalDrive: "Internal"
        case .externalDrive: "External"
        case .unknown: "Local drive"
        }
    }

    var symbol: String {
        self == .internalDrive ? "internaldrive.fill" : "externaldrive.fill"
    }
}

struct DriveSpace: Equatable, Sendable {
    let total: UInt64
    let free: UInt64

    init(total: UInt64, free: UInt64) {
        self.total = total
        self.free = min(free, total)
    }

    var used: UInt64 { total - free }
    var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
    var usedPercent: Int { Int((usedFraction * 100).rounded()) }
    var freePercent: Int { 100 - usedPercent }

    static func combined(_ spaces: some Sequence<DriveSpace>) -> DriveSpace? {
        let sum = spaces.reduce(into: (total: UInt64(0), free: UInt64(0))) { sum, space in
            sum.total += space.total
            sum.free += space.free
        }
        return sum.total > 0 ? DriveSpace(total: sum.total, free: sum.free) : nil
    }
}

struct StoragePool: Equatable, Sendable {
    enum ID: Hashable, Sendable {
        case apfs(String)
        case filesystem(String)
    }

    let id: ID
    let space: DriveSpace
}

struct Drive: Identifiable, Equatable, Sendable {
    enum PreferenceID: Hashable, Sendable {
        case uuid(UUID)
        case attachment(UInt64)
    }

    let id: String
    let preferenceID: PreferenceID?
    let name: String
    let location: DriveLocation
    let pools: [StoragePool]
    let isStartup: Bool
    let sharesAPFSSpace: Bool

    var space: DriveSpace? { DriveSpace.combined(pools.lazy.map(\.space)) }

    func isExcluded(by exclusions: Set<PreferenceID>) -> Bool {
        preferenceID.map(exclusions.contains) ?? false
    }
}

struct CombinedStorage {
    let space: DriveSpace?
    let includedDrives: Int
    let measuredDrives: Int

    init(drives: [Drive], excluding exclusions: Set<Drive.PreferenceID> = []) {
        let included = drives.filter { !$0.isExcluded(by: exclusions) }
        // An APFS container can appear on multiple physical drives, such as a Fusion Drive.
        let pools = Dictionary(included.flatMap(\.pools).map { ($0.id, $0.space) }, uniquingKeysWith: { first, _ in first })
        space = DriveSpace.combined(pools.values)
        includedDrives = included.count
        measuredDrives = included.filter { $0.space != nil }.count
    }
}

enum GaugeStyle: String, CaseIterable {
    case bar = "Bar"
    case ring = "Ring"
    case arc = "Arc"
}

struct WidgetDisplay: Equatable {
    static let minimumCombinedDriveCount = 2

    var gaugeStyle: GaugeStyle = .bar
    var showsCombinedStorage = false
    var showsPercentages = false
    var showsSensors = false
    var excludedDriveIDs: Set<Drive.PreferenceID> = []
    var showsDrives = true
    var hiddenDriveIDs: Set<Drive.PreferenceID> = []

    func visibleDrives(_ drives: [Drive]) -> [Drive] {
        showsDrives ? drives.filter { !$0.isExcluded(by: hiddenDriveIDs) } : []
    }
}

struct WidgetGrid {
    static let cardWidth: CGFloat = 156
    static let spacing: CGFloat = 10
    static let padding: CGFloat = 14
    static let headerHeight: CGFloat = 26
    static let settingsWidth: CGFloat = 27
    static let summaryHeight: CGFloat = 72
    static let sensorStripHeight: CGFloat = 77
    static let sensorColumnMinHeight: CGFloat = 136

    let columns: Int
    let rows: Int
    let driveHeight: CGFloat
    let showsSummary: Bool
    let sensorsBesideDrive: Bool
    let showsSensorStrip: Bool
    let sensorsOnly: Bool
    var hasSensors: Bool { sensorsOnly || sensorsBesideDrive || showsSensorStrip }

    init(drives: [Drive], display: WidgetDisplay) {
        let visible = display.visibleDrives(drives)
        self.init(driveCount: visible.count, display: display,
                  allHidden: !drives.isEmpty && visible.isEmpty)
    }

    init(driveCount: Int, display: WidgetDisplay = WidgetDisplay(), allHidden: Bool = false) {
        sensorsOnly = !display.showsDrives || allHidden
        let driveCount = sensorsOnly ? 0 : driveCount
        let count = max(driveCount, 1)
        columns = count == 4 ? 2 : min(count, 3)
        rows = (count + columns - 1) / columns
        showsSummary = display.showsCombinedStorage && driveCount >= WidgetDisplay.minimumCombinedDriveCount
        sensorsBesideDrive = !sensorsOnly && display.showsSensors && count == 1
        showsSensorStrip = display.showsSensors && count > 1
        let gaugeHeight: CGFloat = display.gaugeStyle == .bar ? 114 : 160
        driveHeight = sensorsOnly ? 160 : (sensorsBesideDrive ? max(gaugeHeight, Self.sensorColumnMinHeight) : gaugeHeight)
    }

    var width: CGFloat {
        let widthColumns = sensorsBesideDrive ? 2 : columns
        return CGFloat(widthColumns) * Self.cardWidth + CGFloat(widthColumns - 1) * Self.spacing + 2 * Self.padding
    }

    var gridHeight: CGFloat {
        CGFloat(rows) * driveHeight + CGFloat(rows - 1) * Self.spacing
    }

    var surroundingHeight: CGFloat {
        Self.headerHeight + Self.spacing + 2 * Self.padding
            + (showsSummary ? Self.summaryHeight + Self.spacing : 0)
            + (showsSensorStrip ? Self.sensorStripHeight + Self.spacing : 0)
    }

    var height: CGFloat { gridHeight + surroundingHeight }
}
