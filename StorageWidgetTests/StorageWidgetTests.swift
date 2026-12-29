import AppKit
import ServiceManagement
import SwiftUI
import XCTest

final class StorageWidgetTests: XCTestCase {
    @MainActor
    func testDiskArcMenuBarMarkUsesSystemTint() {
        let mark = DiskArcGlyph.statusImage()
        XCTAssertTrue(mark.isTemplate)
        XCTAssertTrue(mark.isValid)
        XCTAssertEqual(mark.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(mark.accessibilityDescription, "DiskArc")
    }

    func testConnectedPhysicalDisksAppearExactlyOnce() throws {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["list", "-plist", "physical"]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let physicalIDs = try XCTUnwrap(plist["WholeDisks"] as? [String])
        let drives = try DriveScanner.scan()
        XCTAssertEqual(drives.map(\.id).sorted(), physicalIDs.sorted())
        let preferenceIDs = drives.compactMap(\.preferenceID)
        XCTAssertEqual(Set(preferenceIDs).count, preferenceIDs.count)
        XCTAssertEqual(drives.filter(\.isStartup).count, 1)
        let boot = try XCTUnwrap(drives.first)
        XCTAssertTrue(boot.isStartup)
        let space = try XCTUnwrap(boot.space)
        XCTAssertGreaterThan(space.total, 0)
        XCTAssertEqual(space.used + space.free, space.total)
        XCTAssertTrue((0...1).contains(space.usedFraction))
    }

    func testThreeDrivesUseOneRow() {
        let grid = WidgetGrid(driveCount: 3)
        XCTAssertEqual(grid.columns, 3)
        XCTAssertEqual(grid.rows, 1)
        XCTAssertEqual(grid.width, 516)
        XCTAssertEqual(grid.height, 178)
    }

    func testTopRightPlacementReservesDriveIconsAcrossDisplaysAndDriveCounts() {
        let placement = WidgetPlacement()
        let screens = [
            CGRect(x: 0, y: 100, width: 2560, height: 1310),
            CGRect(x: 0, y: 0, width: 1728, height: 1085),
            CGRect(x: -1728, y: 0, width: 1728, height: 1085)
        ]
        for screen in screens {
            for count in [0, 1, 2, 3, 4, 6, 1] {
                let display = WidgetDisplay(gaugeStyle: .arc, showsCombinedStorage: true)
                let layout = WidgetGrid(driveCount: count, display: display)
                let frame = placement.frame(for: layout, in: screen)
                XCTAssertEqual(frame.maxX, screen.maxX - 120)
                XCTAssertEqual(frame.maxY, screen.maxY - 12)
                XCTAssertEqual(frame.width, layout.width)
                XCTAssertEqual(frame.height, layout.height)
            }
        }
    }

    func testDraggedPositionPersistsAndClampingDoesNotReplaceIt() throws {
        let suite = "StorageWidgetTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let screen = CGRect(x: -1600, y: 40, width: 1600, height: 900)
        let original = CGRect(x: -1540, y: 70, width: 184, height: 178)
        let dragged = WidgetPlacement(frame: original, in: screen, secondaryDisplay: "secondary")
        dragged.save(to: defaults)
        let restored = try XCTUnwrap(WidgetPlacement.load(from: defaults))
        XCTAssertEqual(restored, dragged)
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertEqual(restored.frame(for: WidgetGrid(driveCount: 6), in: small), small)
        XCTAssertEqual(restored.frame(for: WidgetGrid(driveCount: 1), in: screen), original)
        XCTAssertEqual(restored.frame(for: WidgetGrid(driveCount: 6), in: screen).origin, original.origin)

        let right = CGRect(x: -245, y: 732, width: 184, height: 178)
        let moved = WidgetPlacement(frame: right, in: screen)
        let expanded = moved.frame(for: WidgetGrid(driveCount: 6), in: screen)
        XCTAssertEqual(expanded.maxX, right.maxX)
        XCTAssertEqual(expanded.maxY, right.maxY)
    }

    @MainActor
    func testDesktopPanelDragsFromTitleAndGaugeOnlySaveOnRelease() throws {
        _ = NSApplication.shared
        let panel = DesktopPanel(contentRect: NSRect(x: 200, y: 250, width: 184, height: 224),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var saves = 0
        panel.onDragEnd = { saves += 1 }
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                       eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        let origin = panel.frame.origin
        for point in [NSPoint(x: 55, y: 197), NSPoint(x: 92, y: 90)] {
            let before = saves
            try send(.leftMouseDown, at: point)
            try send(.leftMouseDragged, at: NSPoint(x: point.x + 42, y: point.y + 12))
            XCTAssertTrue(panel.isDraggingWidget)
            XCTAssertEqual(saves, before)
            try send(.leftMouseUp, at: point)
            XCTAssertFalse(panel.isDraggingWidget)
            XCTAssertEqual(saves, before + 1)
        }
        XCTAssertEqual(panel.frame.origin, NSPoint(x: origin.x + 84, y: origin.y + 24))
        let click = NSPoint(x: 40, y: 60)
        try send(.leftMouseDown, at: click)
        try send(.leftMouseUp, at: click)
        panel.setFrameOrigin(origin)
        XCTAssertEqual(saves, 2)
    }

    func testCircularStylesAndSummaryKeepThreeDrivesInOneRow() {
        let bar = WidgetGrid(driveCount: 3)
        let ring = WidgetGrid(driveCount: 3, display: WidgetDisplay(gaugeStyle: .ring))
        let arcWithSummary = WidgetGrid(driveCount: 3, display: WidgetDisplay(
            gaugeStyle: .arc, showsCombinedStorage: true, showsPercentages: true
        ))
        XCTAssertEqual(arcWithSummary.columns, 3)
        XCTAssertEqual(arcWithSummary.rows, 1)
        XCTAssertEqual(arcWithSummary.width, bar.width)
        XCTAssertEqual(arcWithSummary.gridHeight, ring.gridHeight)
        XCTAssertGreaterThan(ring.height, bar.height)
        XCTAssertEqual(arcWithSummary.height - ring.height, WidgetGrid.summaryHeight + WidgetGrid.spacing)
        XCTAssertFalse(WidgetGrid(driveCount: 0, display: WidgetDisplay(showsCombinedStorage: true)).showsSummary)
    }

    func testCombinedStorageHidesWithOneDriveAndReturnsWithTwo() {
        for style in GaugeStyle.allCases {
            let enabled = WidgetDisplay(gaugeStyle: style, showsCombinedStorage: true)
            let disabled = WidgetDisplay(gaugeStyle: style)
            let single = WidgetGrid(driveCount: 1, display: enabled)
            XCTAssertFalse(single.showsSummary)
            XCTAssertEqual(single.height, WidgetGrid(driveCount: 1, display: disabled).height)

            let pair = WidgetGrid(driveCount: 2, display: enabled)
            XCTAssertTrue(pair.showsSummary)
            XCTAssertEqual(pair.height - single.height, WidgetGrid.summaryHeight + WidgetGrid.spacing)
            XCTAssertFalse(WidgetGrid(driveCount: 2, display: disabled).showsSummary)
        }
    }

    func testSensorLayoutKeepsDrivesVisibleAndTopRightAligned() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1085)
        for style in GaugeStyle.allCases {
            for count in [0, 1, 2, 3, 4, 6] {
                var display = WidgetDisplay(gaugeStyle: style, showsCombinedStorage: true)
                let storage = WidgetGrid(driveCount: count, display: display)
                display.showsSensors = true
                let combined = WidgetGrid(driveCount: count, display: display)
                XCTAssertEqual(combined.columns, storage.columns)
                XCTAssertEqual(combined.rows, storage.rows)
                XCTAssertEqual(combined.showsSummary, storage.showsSummary)
                XCTAssertEqual(combined.sensorsBesideDrive, count <= 1)
                XCTAssertEqual(combined.showsSensorStrip, count > 1)
                XCTAssertEqual(combined.width, count <= 1 ? 350 : storage.width)
                let strip = WidgetGrid.sensorStripHeight + WidgetGrid.spacing
                let extraHeight: CGFloat = count <= 1 ? (style == .bar ? 22 : 0) : strip
                XCTAssertEqual(combined.height, storage.height + extraHeight)
                let frame = WidgetPlacement().frame(for: combined, in: screen)
                XCTAssertEqual(frame.maxX, screen.maxX - 120)
                XCTAssertEqual(frame.maxY, screen.maxY - 12)
            }
        }
    }

    func testTemperatureDisplayOrder() {
        XCTAssertEqual(ThermalSource.allCases, [.cpu, .gpu, .pmic, .battery, .ssd])
    }

    @MainActor
    func testFiveTemperaturesFitBesideOneDriveAndBelowMultipleDrives() {
        let hot = SensorReading(fans: [5300, 5700], temperatures: [
            .cpu: 105, .gpu: 100, .battery: 41, .pmic: 102, .ssd: 100
        ])
        for reading in [hot, SensorReading()] {
            let monitor = SensorMonitor(reading: reading)
            for style in GaugeStyle.allCases {
                for count in [1, 2, 3, 4] {
                    let display = WidgetDisplay(gaugeStyle: style, showsSensors: true)
                    let grid = WidgetGrid(driveCount: count, display: display)
                    let strip = grid.showsSensorStrip
                    let width = strip ? grid.width - 2 * WidgetGrid.padding : WidgetGrid.cardWidth
                    let height = strip ? WidgetGrid.sensorStripHeight : grid.driveHeight
                    let view = SensorView(monitor: monitor, accent: .green, compact: !strip && style == .bar, isStrip: strip)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                    let size = NSHostingView(rootView: view).intrinsicContentSize
                    XCTAssertGreaterThan(size.height, 0)
                    XCTAssertLessThanOrEqual(size.height, height, "\(style), \(count) drives")
                }
            }
        }
    }

    func testSMCSensorDecodingRejectsInvalidTypesAndTruncatedData() {
        XCTAssertEqual(SMCReader.decode("flt ", bytes: [0, 0, 0x78, 0x42]), 62)
        XCTAssertEqual(SMCReader.decode("fpe2", bytes: [0x1f, 0x40]), 2000)
        XCTAssertEqual(SMCReader.decode("sp78", bytes: [0x20, 0x80]), 32.5)
        XCTAssertEqual(SMCReader.decode("ui8 ", bytes: [2]), 2)
        XCTAssertEqual(SMCReader.decode("ui32", bytes: [0, 0, 1, 2]), 258)
        XCTAssertNil(SMCReader.decode("flt ", bytes: [0]))
        XCTAssertNil(SMCReader.decode("flt ", bytes: [0, 0, 0xc0, 0x7f]))
        XCTAssertNil(SMCReader.decode("ioft", bytes: [0, 0, 0, 0]))
    }

    func testFansStopAtZeroAndSpeedTracksActualRPM() {
        XCTAssertEqual(SensorReading.rpm(0), 0)
        XCTAssertEqual(SensorReading.rpm(2101.96), 2102)
        XCTAssertNil(SensorReading.rpm(-1))
        XCTAssertNil(SensorReading.rpm(.infinity))
        XCTAssertEqual(SensorReading.animationSpeed(rpm: nil), 0)
        XCTAssertEqual(SensorReading.animationSpeed(rpm: 0), 0)
        XCTAssertEqual(SensorReading.animationSpeed(rpm: 3000), 2 * SensorReading.animationSpeed(rpm: 1500))
    }

    func testTemperatureScalesAndInactiveProbes() {
        XCTAssertEqual(SensorReading.mean([0, -3, .nan, 5, 54, 60, 255]), 57)
        XCTAssertNil(SensorReading.mean([0, .infinity]))
        XCTAssertNil(SensorReading.temperature(nil))
        for source in ThermalSource.allCases {
            XCTAssertEqual(source.fraction(0), 0)
            XCTAssertLessThan(source.fraction(28), source.fraction(40))
            XCTAssertEqual(source.fraction(120), 1)
        }
        XCTAssertGreaterThan(ThermalSource.battery.fraction(40), ThermalSource.cpu.fraction(40))
        XCTAssertEqual(ThermalSource.ssd.fraction(50), 0.5)
    }

    func testCombinedStorageDeduplicatesAPFSAndTracksUnavailableDrives() throws {
        let shared = StoragePool(id: .apfs("disk3"), space: DriveSpace(total: 100, free: 40))
        let separate = StoragePool(id: .filesystem("disk5s1"), space: DriveSpace(total: 50, free: 10))
        let first = Drive(id: "disk0", preferenceID: .attachment(1), name: "Internal", location: .internalDrive, pools: [shared],
                          isStartup: true, sharesAPFSSpace: true)
        let second = Drive(id: "disk5", preferenceID: .attachment(2), name: "External", location: .externalDrive, pools: [shared, separate],
                           isStartup: false, sharesAPFSSpace: true)
        let unavailable = Drive(id: "disk6", preferenceID: .attachment(3), name: "Unmounted", location: .externalDrive, pools: [],
                                isStartup: false, sharesAPFSSpace: false)

        let drives = [first, second, unavailable]
        let combined = CombinedStorage(drives: drives)
        XCTAssertEqual(combined.includedDrives, 3)
        XCTAssertEqual(combined.measuredDrives, 2)
        let space = try XCTUnwrap(combined.space)
        XCTAssertEqual(space.total, 150)
        XCTAssertEqual(space.used, 100)
        XCTAssertEqual(space.free, 50)
        XCTAssertNil(CombinedStorage(drives: [unavailable]).space)

        let withoutExternal = CombinedStorage(drives: drives, excluding: [.attachment(2)])
        XCTAssertEqual(withoutExternal.space, shared.space)
        XCTAssertEqual(withoutExternal.includedDrives, 2)
        XCTAssertEqual(withoutExternal.measuredDrives, 1)
        XCTAssertEqual(CombinedStorage(drives: drives, excluding: [.attachment(1)]).space, combined.space)

        let none = CombinedStorage(drives: drives, excluding: Set(drives.compactMap(\.preferenceID)))
        XCTAssertNil(none.space)
        XCTAssertEqual(none.includedDrives, 0)
        XCTAssertEqual(none.measuredDrives, 0)
    }

    func testUsedAndFreePercentagesAddToOneHundred() {
        let space = DriveSpace(total: 8, free: 3)
        XCTAssertEqual(space.usedPercent, 63)
        XCTAssertEqual(space.freePercent, 37)
        XCTAssertEqual(DriveSpace(total: 8, free: 0).usedPercent, 100)
        XCTAssertEqual(DriveSpace(total: 8, free: 8).freePercent, 100)
    }

    @MainActor
    func testDisplayOptionsPersist() throws {
        let suite = "StorageWidgetTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppearanceStore(defaults: defaults)
        XCTAssertEqual(settings.display, WidgetDisplay())
        settings.display.gaugeStyle = .arc
        settings.display.showsCombinedStorage = true
        settings.display.showsPercentages = true
        settings.display.showsSensors = true
        let reopened = AppearanceStore(defaults: defaults)
        XCTAssertEqual(reopened.display, WidgetDisplay(gaugeStyle: .arc, showsCombinedStorage: true,
                                                       showsPercentages: true, showsSensors: true))
        reopened.display.showsSensors = false
        XCTAssertFalse(AppearanceStore(defaults: defaults).display.showsSensors)
    }

    @MainActor
    func testDriveExclusionsFollowUUIDAcrossReconnectAndRestart() throws {
        let suite = "StorageWidgetTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let uuid = Drive.PreferenceID.uuid(UUID())
        let external = Drive(id: "disk5", preferenceID: uuid, name: "External", location: .externalDrive,
                             pools: [], isStartup: false, sharesAPFSSpace: false)
        let other = Drive(id: "disk6", preferenceID: .attachment(42), name: "External", location: .externalDrive,
                          pools: [], isStartup: false, sharesAPFSSpace: false)

        let settings = AppearanceStore(defaults: defaults)
        XCTAssertFalse(external.isExcluded(by: settings.display.excludedDriveIDs))
        settings.includeInCombinedStorage(false, drive: external)
        settings.includeInCombinedStorage(false, drive: other)
        XCTAssertTrue(other.isExcluded(by: settings.display.excludedDriveIDs))

        let reopened = AppearanceStore(defaults: defaults)
        let reconnected = Drive(id: "disk7", preferenceID: uuid, name: "Renamed", location: .externalDrive,
                                pools: [], isStartup: false, sharesAPFSSpace: false)
        XCTAssertTrue(reconnected.isExcluded(by: reopened.display.excludedDriveIDs))
        XCTAssertFalse(other.isExcluded(by: reopened.display.excludedDriveIDs))

        reopened.includeInCombinedStorage(true, drive: reconnected)
        XCTAssertTrue(AppearanceStore(defaults: defaults).display.excludedDriveIDs.isEmpty)
    }

    @MainActor
    func testThemeUsesTheMacOSAccent() throws {
        let theme = try XCTUnwrap(RGBColor(color: .controlAccentColor))
        let custom = RGBColor(0xF45D9E)
        XCTAssertEqual(ColorSource.theme.accent(theme: theme, wallpaper: nil, custom: custom), theme)
        XCTAssertEqual(ColorSource.wallpaper.accent(theme: theme, wallpaper: nil, custom: custom), theme)
    }

    @MainActor
    func testWallpaperUsesAColorFromTheCurrentDesktop() async throws {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            throw XCTSkip("This test requires a desktop wallpaper image.")
        }
        let palette = await WallpaperPalette.sample(url)
        let choice = try XCTUnwrap(palette.last)
        XCTAssertEqual(Set(palette).count, palette.count)
        XCTAssertLessThanOrEqual(palette.count, 5)
        let accent = ColorSource.wallpaper.accent(theme: AppearanceStore.systemAccent, wallpaper: choice, custom: RGBColor(0))
        XCTAssertEqual(accent, choice)
    }

    @MainActor
    func testExactCustomColorPersists() throws {
        let suite = "StorageWidgetTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let color = try XCTUnwrap(RGBColor(hex: " #ea5185 "))
        XCTAssertEqual(color.hex, "#EA5185")
        XCTAssertNil(RGBColor(hex: "#EA518"))
        XCTAssertNil(RGBColor(hex: "#EA51ZZ"))
        XCTAssertNil(RGBColor(hex: "+A5185"))

        let settings = AppearanceStore(defaults: defaults)
        settings.selectSource(.custom, screen: nil)
        settings.setCustomColor(color)
        XCTAssertEqual(settings.accent, color)
        let reopened = AppearanceStore(defaults: defaults)
        XCTAssertEqual(reopened.source, .custom)
        XCTAssertEqual(reopened.accent, color)
    }
}

final class LoginItemTests: XCTestCase {
    private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var registrations = 0
        var failRegistration = false

        func register() throws {
            registrations += 1
            if failRegistration { throw CocoaError(.fileWriteNoPermission) }
            status = .enabled
        }

        func unregister() throws {
            status = .notRegistered
        }
    }

    private let service = Service()
    private let suite = "LoginItemTests.\(UUID())"
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: suite)
    }

    private var installed: LoginItem {
        LoginItem(service: service, defaults: defaults, appURL: URL(fileURLWithPath: "/Applications/DiskArc.app"))
    }

    func testOnlyInstalledCopyRegistersAndMenuOptOutPersists() throws {
        let build = LoginItem(service: service, defaults: defaults, appURL: URL(fileURLWithPath: "/tmp/Build/DiskArc.app"))
        try build.configureIfNeeded()
        XCTAssertEqual(service.registrations, 0)

        try installed.configureIfNeeded()
        XCTAssertEqual(installed.status, .enabled)
        try installed.toggle()
        try installed.configureIfNeeded()
        XCTAssertEqual(installed.status, .notRegistered)
        XCTAssertEqual(service.registrations, 1)
        try installed.toggle()
        XCTAssertEqual(installed.status, .enabled)
    }

    func testFirstLaunchWithNoLoginItemRecord() throws {
        service.status = .notFound
        try installed.configureIfNeeded()
        XCTAssertEqual(service.status, .enabled)

        service.status = .notFound
        try installed.configureIfNeeded()
        XCTAssertEqual(service.registrations, 1)
        try installed.toggle()
        XCTAssertEqual(service.status, .enabled)
    }

    func testExistingLoginItemAndRemovalInSystemSettingsAreRespected() throws {
        service.status = .enabled
        try installed.configureIfNeeded()
        service.status = .notRegistered
        try installed.configureIfNeeded()
        XCTAssertEqual(service.registrations, 0)
    }

    func testDoesNotOverrideApprovalRequirement() throws {
        service.status = .requiresApproval
        try installed.configureIfNeeded()
        XCTAssertEqual(installed.status, .requiresApproval)
        XCTAssertEqual(service.registrations, 0)
    }

    func testFailedRegistrationCanRetryOnNextLaunch() throws {
        service.failRegistration = true
        XCTAssertThrowsError(try installed.configureIfNeeded())
        service.failRegistration = false
        try installed.configureIfNeeded()
        XCTAssertEqual(installed.status, .enabled)
        XCTAssertEqual(service.registrations, 2)
    }
}
