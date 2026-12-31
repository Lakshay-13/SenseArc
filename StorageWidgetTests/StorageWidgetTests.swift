import AppKit
import Combine
import Security
import ServiceManagement
import SwiftUI
import XCTest

final class StorageWidgetTests: XCTestCase {
    @MainActor
    func testSenseArcMenuBarMarkUsesSystemTint() {
        let mark = SenseArcGlyph.statusImage()
        XCTAssertTrue(mark.isTemplate)
        XCTAssertTrue(mark.isValid)
        XCTAssertEqual(mark.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(mark.accessibilityDescription, "SenseArc")
    }

    func testSenseArcMarkFitsBothMenuAndWidgetSizes() {
        for size in [CGFloat(18), 24] {
            let square = CGRect(x: 0, y: 0, width: size, height: size)
            let upper = SenseArcGlyph.path(for: .upper, in: square)
            let lower = SenseArcGlyph.path(for: .lower, in: square)
            let signal = SenseArcGlyph.path(for: .signal, in: square)
            for path in [upper, lower, signal] {
                XCTAssertFalse(path.isEmpty)
                XCTAssertTrue(square.contains(path.boundingBoxOfPath))
            }
            XCTAssertLessThan(upper.boundingBoxOfPath.maxY, square.midY)
            XCTAssertGreaterThan(lower.boundingBoxOfPath.minY, square.midY)
            XCTAssertTrue(signal.contains(CGPoint(x: square.midX, y: square.midY)))
        }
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
        XCTAssertEqual(ThermalSource.displayed, [.cpu, .gpu, .battery, .ssd])
        XCTAssertTrue(ThermalSource.allCases.contains(.pmic))
    }

    func testBatteryAndSSDMatchAtTheSameDisplayedTemperature() {
        XCTAssertEqual(ThermalSource.battery.scale, ThermalSource.ssd.scale)
        for degree in 10...100 {
            let temperature = Double(degree)
            XCTAssertEqual(ThermalSource.battery.fraction(temperature - 0.49),
                           ThermalSource.ssd.fraction(temperature + 0.49))
        }
        XCTAssertEqual(ThermalSource.battery.fraction(29), 0.15, accuracy: 0.001)
    }

    func testSystemPowerDisplaysWattsAndOnlyClampsTheBar() throws {
        for invalid in [nil, 0, -1, .infinity, .nan, 65_535] as [Double?] {
            XCTAssertNil(SystemPower(invalid))
        }
        XCTAssertNil(SensorReading().systemPower)
        XCTAssertEqual(SystemPower(0.4)?.label, "<1 W")
        XCTAssertEqual(SystemPower(47.6)?.label, "48 W")
        XCTAssertEqual(try XCTUnwrap(SystemPower(75)).fraction, 0.5)
        let high = try XCTUnwrap(SystemPower(175))
        XCTAssertEqual(high.label, "175 W")
        XCTAssertEqual(high.fraction, 1)
    }

    func testCPUAverageAndHighestUseTheSameActiveProbes() throws {
        let probes = try XCTUnwrap(CPUProbeSummary([0, .nan, 72.5, 82, 255, .infinity, 94.5]))
        XCTAssertEqual(probes.average, 83)
        XCTAssertEqual(probes.highest, 94.5)
        let reading = SensorReading(temperatures: [.cpu: 96, .gpu: 85], cpuProbes: probes)
        XCTAssertEqual(reading.temperature(for: .cpu), 83)
        XCTAssertEqual(reading.temperature(for: .gpu), 85)
        XCTAssertEqual(reading.temperatures[.cpu], 96)
        XCTAssertEqual(FanSnapshot(fans: [], reading: reading).hottestProcessor, 85)
    }

    func testCPUProbeKeysExcludeOtherSensorGroupsAndUppercaseSuffixes() {
        let keys = ["ftP0", "ftPr", "ftE1", "ftG0", "ftS0", "ftPN", "ftP!", "ftP", "TCMb", "TB0T", "TH0x"]
        XCTAssertEqual(keys.filter(CPUProbeSummary.isProbeKey), ["ftP0", "ftPr", "ftE1"])
    }

    func testCPUDisplayFallsBackWithoutMultipleValidProbes() {
        for samples in [[], [0, .nan], [85, 255]] as [[Double]] {
            let reading = SensorReading(temperatures: [.cpu: 91], cpuProbes: CPUProbeSummary(samples))
            XCTAssertNil(reading.cpuProbes)
            XCTAssertEqual(reading.temperature(for: .cpu), 91)
        }
        XCTAssertNil(SensorReading().temperature(for: .cpu))
        let probesOnly = SensorReading(cpuProbes: CPUProbeSummary([60, 80]))
        XCTAssertEqual(probesOnly.temperature(for: .cpu), 70)
        XCTAssertNil(probesOnly.temperatures[.cpu])
    }

    @MainActor
    func testPeakDotTracksTheTemperatureGapInsideTheBar() {
        let cpu = ThermalSource.cpu
        for width: CGFloat in [61, 76, 160] {
            let endOfFill = width * cpu.fraction(80)
            XCTAssertEqual(SensorBar.peakCenter(cpu.fraction(80), width: width), endOfFill)
            XCTAssertEqual(SensorBar.peakCenter(cpu.fraction(90), width: width) - endOfFill,
                           width * 10 / 80, accuracy: 0.001)
            XCTAssertEqual(SensorBar.peakCenter(cpu.fraction(10), width: width), 2)
            XCTAssertEqual(SensorBar.peakCenter(cpu.fraction(105), width: width), width - 2)
        }
    }

    @MainActor
    func testPeakGlintTurnsInsideTheDotWithoutPulsingOrChangingItsColor() throws {
        let view = PeakSparkle.GlintView(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
        view.layoutSubtreeIfNeeded()
        view.update(hue: 0, reduceMotion: false)
        let star = view.star
        XCTAssertEqual(star.position, CGPoint(x: 2, y: 2))
        let bounds = try XCTUnwrap(star.path?.boundingBoxOfPath)
        XCTAssertEqual(bounds.width, 3.2, accuracy: 0.001)
        XCTAssertEqual(bounds.height, bounds.width)
        XCTAssertEqual(star.animationKeys(), ["glint"])
        let turn = try XCTUnwrap(star.animation(forKey: "glint") as? CAKeyframeAnimation)
        XCTAssertEqual(turn.keyPath, "transform.rotation.z")
        XCTAssertEqual(turn.repeatCount, .infinity)
        XCTAssertEqual(star.opacity, 1)
        let hot = try XCTUnwrap(star.fillColor)
        XCTAssertNotEqual(hot, NSColor.white.cgColor)
        view.update(hue: 1.0 / 3, reduceMotion: true)
        XCTAssertNil(star.animation(forKey: "glint"))
        XCTAssertNotEqual(star.fillColor, hot)
        XCTAssertEqual(star.opacity, 1)
    }

    @MainActor
    func testTemperaturesAndPowerFitWithAndWithoutDrives() {
        let hot = SensorReading(fans: [5300, 5700], temperatures: [
            .cpu: 105, .gpu: 100, .battery: 41, .pmic: 102, .ssd: 100
        ], systemPower: SystemPower(185))
        var withPeak = hot
        withPeak.cpuProbes = CPUProbeSummary([100, 110])
        for reading in [hot, withPeak, SensorReading()] {
            let monitor = SensorMonitor(reading: reading)
            for style in GaugeStyle.allCases {
                for count in [0, 1, 2, 3, 4] {
                    var display = WidgetDisplay(gaugeStyle: style, showsSensors: true)
                    display.showsDrives = count > 0
                    let grid = WidgetGrid(driveCount: count, display: display)
                    let strip = grid.showsSensorStrip
                    let width = strip ? grid.width - 2 * WidgetGrid.padding : WidgetGrid.cardWidth
                    let height = strip ? WidgetGrid.sensorStripHeight : grid.driveHeight
                    let view = SensorView(monitor: monitor, accent: .green, compact: grid.sensorsBesideDrive && style == .bar,
                                          isStrip: strip, standalone: grid.sensorsOnly)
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
        LoginItem(service: service, defaults: defaults, appURL: URL(fileURLWithPath: "/Applications/SenseArc.app"))
    }

    func testOnlyInstalledCopyRegistersAndMenuOptOutPersists() throws {
        let build = LoginItem(service: service, defaults: defaults, appURL: URL(fileURLWithPath: "/tmp/Build/SenseArc.app"))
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

private final class TestFanWriter: FanWriter {
    var modes = [0, 0]
    var targets = [1700, 1800]
    var minimums = [1458.0, 1458.0]
    var maximums = [5777.0, 5777.0]
    var writes: [Int] = []
    var rejectTarget: Int?
    var rejectMode: Int?
    var failRestore = false
    var ignoreTarget = false
    var deferClaim = false
    var releases: [Int] = []

    func mode(_ index: Int) -> Int? { modes[index] }
    func target(_ index: Int) -> Double? { Double(targets[index]) }
    func setManual(_ enabled: Bool, fan: Int) -> Bool {
        if enabled ? rejectMode == fan : failRestore { return false }
        if enabled && deferClaim { return true }
        if !enabled { releases.append(fan) }
        modes[fan] = enabled ? 1 : 0
        return true
    }
    func setTarget(_ rpm: Int, fan: Int) -> Bool {
        if rejectTarget == fan { return false }
        writes.append(rpm)
        if !ignoreTarget { targets[fan] = rpm }
        return true
    }

    func snapshot(cpu: Double = 75, gpu: Double = 55, actual: Int? = nil, speeds: [Double]? = nil) -> FanSnapshot {
        let fans = (0...1).map {
            FanSample(mode: modes[$0], minimum: minimums[$0], maximum: maximums[$0],
                      actual: speeds?[$0] ?? Double(actual ?? targets[$0]), target: Double(targets[$0]))
        }
        let reading = SensorReading(temperatures: [.cpu: cpu, .gpu: gpu, .pmic: 58, .battery: 32, .ssd: 33])
        return FanSnapshot(fans: fans, reading: reading)
    }
}

final class FanControlTests: XCTestCase {
    @MainActor
    func testHeartbeatsOnlyPublishVisibleSessionChanges() {
        let controller = FanController()
        var messages: [String] = []
        let observation = controller.$message.dropFirst().sink { messages.append($0) }
        defer { observation.cancel() }
        for mode in [FanPlan.Mode.curve, .boost, .manual] {
            let plan = FanPlan(mode: mode)
            for _ in 0..<5 {
                controller.updateRunningMessage(for: plan)
            }
        }
        XCTAssertEqual(messages, ["Curve active", "Boost active", "Manual active"])
        XCTAssertFalse(controller.enabled)
    }

    func testRejectsReplacedHelperBeforeAuthorization() throws {
        let product = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("SenseArc.app")
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        try FileManager.default.copyItem(at: product, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        func valid() throws -> Bool {
            var code: SecStaticCode?
            XCTAssertEqual(SecStaticCodeCreateWithPath(copy as CFURL, [], &code), errSecSuccess)
            return FanAuthorization.validatesBundle(try XCTUnwrap(code))
        }
        XCTAssertTrue(try valid())
        let helper = copy.appendingPathComponent("Contents/Helpers/SenseArcFan")
        try Data("untrusted".utf8).write(to: helper, options: .atomic)
        XCTAssertFalse(try valid())
    }

    func testProfilesAndRequestBoundaries() {
        for mode in FanPlan.Mode.allCases {
            let plan = FanPlan(mode: mode)
            XCTAssertEqual(FanPlan(arguments: plan.arguments), plan)
            for temperature in 10...130 {
                let targets = plan.targets(at: Double(temperature))
                switch mode {
                case .boost: XCTAssertEqual(targets, [5300, 5724])
                case .manual, .curve:
                    XCTAssertTrue((1350...5000).contains(targets[0]))
                    XCTAssertTrue((1458...5400).contains(targets[1]))
                    XCTAssertEqual(targets[1], targets[0] * 108 / 100)
                }
            }
        }
        let curve = FanPlan(mode: .curve)
        XCTAssertEqual(curve.targets(at: 60), [1800, 1944])
        XCTAssertEqual(curve.targets(at: 72.5), [2400, 2592])
        XCTAssertEqual(curve.targets(at: 85), [3000, 3240])
        XCTAssertEqual(FanPlan.Mode.allCases.map(\.title), ["Boost", "Manual", "Curve"])
        for args in [[], [1], [1, 999], [1, 5001], [1, Int.max], [1, 2500, 5300],
                     [3, 2500, 2500, 60, 85], [0, 2500], [1, 2500, 2700], [2, 2500, 2500, 60, 85]] {
            XCTAssertNil(FanPlan(arguments: args))
        }
    }

    func testManualUsesOneSettingAcrossTheEntireRangeAndRoundsDown() throws {
        for rpm in stride(from: 1350, through: 5000, by: 50) {
            let plan = try XCTUnwrap(FanPlan(arguments: [1, rpm]))
            XCTAssertEqual(plan.arguments, [1, rpm])
            XCTAssertEqual(plan.targets(at: 75), [rpm, rpm + rpm * 8 / 100])
        }
        XCTAssertEqual(FanPlan.secondRPM(for: 1483), 1601)
        XCTAssertEqual(FanPlan.secondRPM(for: 2382), 2572)
    }

    func testManualHeartbeatUpdatesTheLinkedPairFromOneValue() throws {
        let app = try XCTUnwrap(FanLink())
        let peer = try XCTUnwrap(FanLink(id: app.id, appPID: getpid(), appUID: getuid()))
        let writer = TestFanWriter()
        var manual = try XCTUnwrap(FanPlan(arguments: [1, 2500]))
        var session = FanSession(plan: manual)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        manual.manualRPM = 2750
        XCTAssertTrue(app.pulse(plan: manual, expectedUID: getuid()))
        XCTAssertTrue(peer.receive(timeout: 100))
        XCTAssertEqual(peer.receivedPlan?.arguments, [1, 2750])
        try session.update(writer.snapshot(), elapsed: 1, writer: writer, livePlan: peer.receivedPlan)
        XCTAssertEqual(writer.targets, [2750, 2970])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testHelperChecksEachFanAtTheWriteBoundary() {
        for (fan, low, high, boost) in [(0, 1350, 5000, 5300), (1, 1458, 5400, 5724)] {
            for rpm in [low, high, boost] { XCTAssertTrue(FanPlan.permitsWrite(rpm, fan: fan)) }
            for rpm in [0, 1000, low - 1, high + 1, boost - 1, boost + 1, Int.max] {
                XCTAssertFalse(FanPlan.permitsWrite(rpm, fan: fan))
            }
        }
        XCTAssertFalse(FanPlan.permitsWrite(5724, fan: 0))
        XCTAssertFalse(FanPlan.permitsWrite(2500, fan: -1))
        XCTAssertFalse(FanPlan.permitsWrite(2500, fan: 2))
    }

    func testBoostKeepsRunningPastFiveMinutesAndAtHighTemperature() throws {
        let writer = TestFanWriter()
        writer.maximums = [5349, 5777]
        var session = FanSession(plan: FanPlan(mode: .boost))
        try session.update(writer.snapshot(actual: 3200), elapsed: 0, writer: writer)
        XCTAssertEqual(writer.writes, [5300, 5724])
        try session.update(writer.snapshot(actual: 4050), elapsed: 2, writer: writer)
        try session.update(writer.snapshot(actual: 5290), elapsed: 5, writer: writer)
        try session.update(writer.snapshot(), elapsed: 299, writer: writer)
        for elapsed in [300, 901, 3600, 86_400] {
            try session.update(writer.snapshot(), elapsed: Double(elapsed), writer: writer)
            XCTAssertEqual(writer.modes, [1, 1])
        }
        XCTAssertEqual(writer.writes, [5300, 5724])
        try session.update(writer.snapshot(cpu: 95), elapsed: 86_401, writer: writer)
        XCTAssertEqual(writer.modes, [1, 1])
        XCTAssertEqual(writer.targets, [5300, 5724])
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testServiceAcceptsOnlyBoundedValidCommands() throws {
        let id = UUID()
        let encoder = JSONEncoder()
        for command in [FanCommand.ping, .start(id, FanPlan().arguments), .restore(id),
                        .start(id, [1, 1350]), .start(id, [2, 63, 1350, 90, 4000]),
                        .start(id, [1, 5000]), .start(id, [2, 63, 1350, 90, 5000])] {
            XCTAssertEqual(FanCommand.decode(try encoder.encode(command)), command)
        }
        XCTAssertNil(FanCommand.decode(Data(repeating: 0, count: 513)))
        XCTAssertNil(FanCommand.decode(Data("invalid".utf8)))
        for args in [[], [1, 5300], [1, 2500, 2500], [1, 2500, 2700], [6, 1500, 1500, 60, 85], [3, 2500, 2500, 60, 85],
                     [1, 0], [1, 1000], [1, 1349], [2, 63, 1000, 90, 4000], [2, 63, 1300, 90, 4000],
                     [2, 63, 0, 90, 4000], [2, 62, 1350, 90, 4000], [2, 40, 0, 90, 4000],
                     [1, 1350, 5001], [1, 999, 4000], [2, 63, 2250, 80, 1800], [2, 63, 1500, 80, 5050]] {
            XCTAssertNil(FanCommand.decode(try encoder.encode(FanCommand.start(id, args))))
        }
    }

    func testHelperRegistrationPinsApprovedBuildAndAccount() throws {
        let app = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("SenseArc.app")
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(app as CFURL, [], &code), errSecSuccess)
        let bundle = try XCTUnwrap(code)
        let hash = try FanAuthorization.codeHash(bundle)
        let requirement = try XCTUnwrap(FanService.requirement(for: hash))
        var match: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(requirement as CFString, [], &match), errSecSuccess)
        XCTAssertEqual(SecStaticCodeCheckValidity(bundle, [], match), errSecSuccess)
        let data = try FanAuthorization.configuration(appHash: hash, uid: 501)
        let config = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(config["ProgramArguments"] as? [String], [FanAuthorization.installed, "--serve", hash, "501"])
        XCTAssertEqual(config["MachServices"] as? [String: Bool], [FanService.name: true])
        XCTAssertNil(config["RunAtLoad"])
        XCTAssertNil(config["KeepAlive"])
        XCTAssertThrowsError(try FanAuthorization.configuration(appHash: hash, uid: 0))
        XCTAssertThrowsError(try FanAuthorization.configuration(appHash: "invalid", uid: 501))
        XCTAssertNil(FanService.requirement(for: String(repeating: "x", count: 40)))
    }

    func testBoostRequiresBothFansToSupportTheTargetBeforeClaimingEither() {
        let writer = TestFanWriter()
        var session = FanSession(plan: FanPlan(mode: .boost))
        writer.maximums = [5300, 5724]
        let snapshot = writer.snapshot()
        XCTAssertEqual(try session.preflight(snapshot), [5300, 5724])
        for i in 0...1 {
            var fans = snapshot.fans
            fans[i] = FanSample(mode: 0, minimum: 1458, maximum: i == 0 ? 5299 : 5723, actual: 1800, target: 1800)
            let limited = FanSnapshot(fans: fans, reading: snapshot.reading)
            XCTAssertThrowsError(try session.update(limited, elapsed: 0, writer: writer)) {
                XCTAssertEqual($0 as? FanStop, .unsupported)
            }
            XCTAssertTrue(session.owned.isEmpty)
            XCTAssertEqual(writer.modes, [0, 0])
            XCTAssertTrue(writer.writes.isEmpty)
        }
    }

    func testManualAndCurveApplyFullRangeAndRespectEachFansMinimum() throws {
        for mode in [FanPlan.Mode.manual, .curve] {
            let writer = TestFanWriter()
            writer.minimums = [1000, 1457.5]
            writer.targets = [1000, 1458]
            var plan = FanPlan(mode: mode)
            plan.manualRPM = 1350
            plan.curve = try XCTUnwrap(FanCurve(arguments: [63, 1350, 85, 5000]))
            let initialPlan = try XCTUnwrap(FanPlan(arguments: plan.arguments))
            var session = FanSession(plan: initialPlan)
            let low = writer.snapshot(cpu: 63)
            XCTAssertEqual(try session.preflight(low), [1350, 1458])
            try session.update(low, elapsed: 0, writer: writer)
            XCTAssertEqual(writer.writes, [1350, 1458])

            plan.manualRPM = 5000
            try session.update(writer.snapshot(cpu: 85), elapsed: 1, writer: writer, livePlan: plan)
            XCTAssertEqual(writer.targets, [5000, 5400])
            try session.update(writer.snapshot(cpu: 85), elapsed: 10, writer: writer)
            try session.update(writer.snapshot(cpu: 63), elapsed: 11, writer: writer, livePlan: initialPlan)
            if mode == .curve {
                XCTAssertEqual(writer.targets, [5000, 5400])
                try session.update(writer.snapshot(cpu: 63), elapsed: 13, writer: writer)
            }
            XCTAssertEqual(writer.targets, [1350, 1458])
            XCTAssertTrue(session.restore(writer, pause: {}))
        }
    }

    func testHardwareMinimumKeepsMeasuredSpeedWithoutOverridingHigherDemand() throws {
        let writer = TestFanWriter()
        writer.minimums = [1350, 1458]
        writer.targets = [1350, 1458]
        let plan = try XCTUnwrap(FanPlan(arguments: [1, 1350]))
        let session = FanSession(plan: plan)
        XCTAssertEqual(try session.preflight(writer.snapshot(actual: 1362)), [1362, 1470])
        XCTAssertThrowsError(try session.preflight(writer.snapshot(actual: 2100))) {
            XCTAssertEqual($0 as? FanStop, .settling)
        }
        writer.targets[0] = 1380
        XCTAssertThrowsError(try session.preflight(writer.snapshot())) {
            XCTAssertEqual($0 as? FanStop, .higher)
        }
    }

    func testSecondFanFloorRoundsFirstUpWithoutLosingTheRatio() throws {
        let writer = TestFanWriter()
        writer.targets = [1700, 2000]
        var plan = try XCTUnwrap(FanPlan(arguments: [1, 2500]))
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        plan.manualRPM = 1350
        try session.update(writer.snapshot(), elapsed: 1, writer: writer, livePlan: plan)
        XCTAssertEqual(writer.targets, [1852, 2000])
        XCTAssertTrue(session.restore(writer, pause: {}))
        writer.targets = [1350, 1459]
        writer.minimums = [1350, 1458]
        XCTAssertThrowsError(try FanSession(plan: plan).preflight(writer.snapshot())) {
            XCTAssertEqual($0 as? FanStop, .higher)
        }
    }

    func testUnsupportedLiveIncreaseWritesNeitherTarget() throws {
        let writer = TestFanWriter()
        writer.maximums = [5349, 5399]
        var plan = try XCTUnwrap(FanPlan(arguments: [1, 2500]))
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        plan.manualRPM = 5000
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 1, writer: writer, livePlan: plan)) {
            XCTAssertEqual($0 as? FanStop, .unsupported)
        }
        XCTAssertEqual(writer.writes, [2500, 2700])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testExpandedRangeStillRejectsUnsupportedMaximumBeforeClaim() throws {
        for args in [[1, 5000], [2, 63, 1350, 75, 5000]] {
            let writer = TestFanWriter()
            writer.maximums[1] = 5399
            var session = FanSession(plan: try XCTUnwrap(FanPlan(arguments: args)))
            XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 0, writer: writer)) {
                XCTAssertEqual($0 as? FanStop, .unsupported)
            }
            XCTAssertEqual(writer.modes, [0, 0])
            XCTAssertTrue(writer.writes.isEmpty)
        }
    }

    func testLoggedBoostOvershootAllowsCurveHandoff() throws {
        let writer = TestFanWriter()
        writer.maximums = [5349, 5777]
        var session = FanSession(plan: FanPlan(mode: .boost))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        let observed = writer.snapshot(cpu: 73.6, speeds: [5403.9, 5659.3])
        XCTAssertEqual(writer.targets, [5300, 5724])
        try session.update(observed, elapsed: 33, writer: writer)
        XCTAssertThrowsError(try session.update(observed, elapsed: 33.576, writer: writer,
                                                livePlan: FanPlan(mode: .curve))) {
            XCTAssertEqual($0 as? FanStop, .switching)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testMeasuredOvershootDoesNotEndAnyMode() throws {
        for (mode, actual) in [(FanPlan.Mode.boost, 5401), (.manual, 5101), (.curve, 5101)] {
            let writer = TestFanWriter()
            var plan = FanPlan(mode: mode)
            plan.manualRPM = 2500
            var session = FanSession(plan: plan)
            try session.update(writer.snapshot(), elapsed: 0, writer: writer)
            for elapsed in [1.0, 8.0] {
                try session.update(writer.snapshot(actual: actual), elapsed: elapsed, writer: writer)
            }
            XCTAssertEqual(writer.writes.count, 2)
            XCTAssertTrue(session.restore(writer, pause: {}))
            XCTAssertEqual(writer.modes, [0, 0])
        }
    }

    func testLinkedFanCanOvershootWithoutChangingCommandLimits() throws {
        for (mode, limit) in [(FanPlan.Mode.boost, 5724), (.manual, 5400), (.curve, 5400)] {
            let writer = TestFanWriter()
            var plan = FanPlan(mode: mode)
            plan.manualRPM = 5000
            plan.curve = try XCTUnwrap(FanCurve(arguments: [63, 1350, 75, 5000]))
            var session = FanSession(plan: plan)
            try session.update(writer.snapshot(), elapsed: 0, writer: writer)
            try session.update(writer.snapshot(), elapsed: 1, writer: writer)
            let sample = writer.snapshot()
            var fans = sample.fans
            fans[1] = FanSample(mode: 1, minimum: 1458, maximum: 5777,
                                actual: Double(limit + 101), target: Double(limit))
            let high = FanSnapshot(fans: fans, reading: sample.reading)
            try session.update(high, elapsed: 2, writer: writer)
            try session.update(high, elapsed: 9, writer: writer)
            XCTAssertEqual(writer.targets[1], limit)
            XCTAssertFalse(plan.allowedRPM(for: 1).contains(limit + 1))
            XCTAssertTrue(session.restore(writer, pause: {}))
        }
    }

    func testCoastingFromBoostDoesNotBlockCurveOrOverrideSystemDemand() throws {
        let writer = TestFanWriter()
        writer.maximums = [5349, 5777]
        let curve = FanSession(plan: FanPlan(mode: .curve))
        let coast = writer.snapshot(speeds: [5403.9, 5659.3])
        XCTAssertTrue(coast.fansResponding)
        XCTAssertEqual(try curve.preflight(coast), [2500, 2700])
        writer.targets = [3500, 3780]
        XCTAssertThrowsError(try curve.preflight(writer.snapshot())) {
            XCTAssertEqual($0 as? FanStop, .higher)
        }
    }

    func testOnlySustainedLowSpeedShortfallTripsAtOrBelowThreeThousand() throws {
        let writer = TestFanWriter()
        var session = FanSession(plan: FanPlan(mode: .boost))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        let high = writer.snapshot(speeds: [3000.1, 3100])
        XCTAssertTrue(high.fansResponding)
        try session.update(high, elapsed: 1, writer: writer)
        try session.update(high, elapsed: 20, writer: writer)
        let low = writer.snapshot(speeds: [3000, 5724])
        XCTAssertFalse(low.fansResponding)
        try session.update(low, elapsed: 21, writer: writer)
        try session.update(low, elapsed: 26.99, writer: writer)
        XCTAssertThrowsError(try session.update(low, elapsed: 27, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .stalled)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testShortfallTimerResetsOnRecoveryAndIsIndependentPerFan() throws {
        let writer = TestFanWriter()
        var session = FanSession(plan: try XCTUnwrap(FanPlan(arguments: [1, 2500])))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        let within = writer.snapshot(speeds: [2400, 2804])
        XCTAssertTrue(within.fansResponding)
        try session.update(within, elapsed: 1, writer: writer)
        try session.update(within, elapsed: 10, writer: writer)
        let first = writer.snapshot(speeds: [2396, 2700])
        let second = writer.snapshot(speeds: [2604, 2596])
        try session.update(first, elapsed: 11, writer: writer)
        try session.update(second, elapsed: 16, writer: writer)
        try session.update(second, elapsed: 18, writer: writer)
        try session.update(within, elapsed: 20, writer: writer)
        try session.update(second, elapsed: 21, writer: writer)
        try session.update(second, elapsed: 26, writer: writer)
        XCTAssertThrowsError(try session.update(second, elapsed: 27, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .stalled)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testCurveWaitsForSustainedDropButRespondsImmediatelyToHeatAndEdits() throws {
        let writer = TestFanWriter()
        var plan = FanPlan(mode: .curve)
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        for tick in 1...10 {
            let cpu = tick.isMultiple(of: 2) ? 75.0 : 74.0
            try session.update(writer.snapshot(cpu: cpu), elapsed: Double(tick) * 0.4, writer: writer)
        }
        XCTAssertEqual(writer.writes, [2500, 2700])
        try session.update(writer.snapshot(cpu: 80), elapsed: 4.4, writer: writer)
        XCTAssertEqual(writer.targets, [2750, 2970])
        try session.update(writer.snapshot(cpu: 74), elapsed: 5, writer: writer)
        try session.update(writer.snapshot(cpu: 75), elapsed: 6.9, writer: writer)
        XCTAssertEqual(writer.targets, [2750, 2970])
        try session.update(writer.snapshot(cpu: 75), elapsed: 7, writer: writer)
        XCTAssertEqual(writer.targets, [2500, 2700])
        plan.curve.move(3, temperature: 75, rpm: 2350)
        try session.update(writer.snapshot(), elapsed: 7.4, writer: writer, livePlan: plan)
        XCTAssertEqual(writer.targets, [2350, 2538])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testManualKeepsRunningPastFifteenMinutesUntilReleased() throws {
        let writer = TestFanWriter()
        var session = FanSession(plan: try XCTUnwrap(FanPlan(arguments: [1, 2500])))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        XCTAssertEqual(writer.modes, [1, 1])
        XCTAssertEqual(writer.writes, [2500, 2700])
        for elapsed in [899, 900, 901, 3600, 86_400] {
            try session.update(writer.snapshot(), elapsed: Double(elapsed), writer: writer)
            XCTAssertEqual(writer.modes, [1, 1])
            XCTAssertEqual(writer.targets, [2500, 2700])
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
        XCTAssertEqual(writer.writes.count, 2)
    }

    func testAllModesAllowHighValidTemperaturesAtStartAndDuringControl() throws {
        let readings: [ThermalSource: Double] = [.cpu: 100, .gpu: 91, .pmic: 93, .battery: 45, .ssd: 73]
        for mode in FanPlan.Mode.allCases {
            let writer = TestFanWriter()
            var plan = FanPlan(mode: mode)
            plan.manualRPM = 2500
            var session = FanSession(plan: plan)
            let start = FanSnapshot(fans: writer.snapshot().fans, reading: SensorReading(temperatures: readings))
            let targets = plan.targets(at: 100)
            XCTAssertEqual(try session.preflight(start), targets)
            try session.update(start, elapsed: 0, writer: writer)
            let active = FanSnapshot(fans: writer.snapshot().fans, reading: SensorReading(temperatures: readings))
            try session.update(active, elapsed: 10, writer: writer)
            XCTAssertEqual(writer.targets, targets)
            XCTAssertEqual(writer.modes, [1, 1])
            XCTAssertTrue(session.restore(writer, pause: {}))
            XCTAssertEqual(writer.modes, [0, 0])
        }
    }

    func testMissingOrInvalidReadingsStillBlockEverySensor() {
        let sample = TestFanWriter().snapshot(cpu: 99)
        for source in ThermalSource.allCases {
            for invalid: Double? in [nil, .nan, .infinity, 0] {
                var readings = sample.reading.temperatures
                readings[source] = invalid
                let snapshot = FanSnapshot(fans: sample.fans, reading: SensorReading(temperatures: readings))
                XCTAssertThrowsError(try snapshot.validate()) {
                    XCTAssertEqual($0 as? FanStop, .missing)
                }
            }
        }
    }

    func testNoClaimOfManualSystemOrUnverifiableFans() {
        let writer = TestFanWriter()
        var session = FanSession(plan: FanPlan())
        let missing = FanSnapshot(fans: writer.snapshot().fans, reading: SensorReading())
        for snapshot in [missing, writer.snapshot(actual: 6000), writer.snapshot(cpu: .nan)] {
            XCTAssertThrowsError(try session.update(snapshot, elapsed: 0, writer: writer))
            XCTAssertTrue(session.owned.isEmpty)
        }
        for mode in [1, 3] {
            writer.modes = [0, mode]
            XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 0, writer: writer))
            XCTAssertTrue(session.restore(writer, pause: {}))
            XCTAssertEqual(writer.modes, [0, mode])
        }
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testDelayedManualAndTargetAcknowledgements() throws {
        let writer = TestFanWriter()
        writer.deferClaim = true
        var session = FanSession(plan: FanPlan())
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        XCTAssertTrue(writer.writes.isEmpty)
        writer.modes[0] = 1
        try session.update(writer.snapshot(), elapsed: 0.4, writer: writer)
        XCTAssertTrue(writer.writes.isEmpty)
        writer.modes[1] = 1
        writer.ignoreTarget = true
        try session.update(writer.snapshot(), elapsed: 0.8, writer: writer)
        try session.update(writer.snapshot(), elapsed: 1.2, writer: writer)
        writer.targets = [5300, 5724]
        try session.update(writer.snapshot(), elapsed: 1.6, writer: writer)
        XCTAssertEqual(writer.writes, [5300, 5724])
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testLateClaimAfterAutomaticReadIsReleasedAgain() throws {
        let writer = TestFanWriter()
        writer.deferClaim = true
        var session = FanSession(plan: FanPlan())
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        var tick = 0
        XCTAssertTrue(session.restore(writer) {
            tick += 1
            if tick == 14 { writer.modes[0] = 1 }
        })
        XCTAssertGreaterThanOrEqual(tick, 30)
        XCTAssertEqual(writer.releases, [0, 1, 0])
        XCTAssertEqual(writer.modes, [0, 0])
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testCurveUsesCPUMeanForPreviewPreflightAndLiveTargets() throws {
        let writer = TestFanWriter()
        var session = FanSession(plan: FanPlan(mode: .curve))
        var reading = writer.snapshot(cpu: 91).reading
        reading.cpuProbes = CPUProbeSummary([0, 60, 72, 93, .nan])
        let start = FanSnapshot(fans: writer.snapshot().fans, reading: reading)
        XCTAssertEqual(start.hottestProcessor, 75)
        XCTAssertEqual(try session.preflight(start), [2500, 2700])
        try session.update(start, elapsed: 0, writer: writer)
        XCTAssertEqual(writer.targets, [2500, 2700])

        reading.cpuProbes = CPUProbeSummary([60, 65, 85])
        try session.update(FanSnapshot(fans: writer.snapshot().fans, reading: reading), elapsed: 1, writer: writer)
        XCTAssertEqual(writer.targets, [2500, 2700])
        try session.update(FanSnapshot(fans: writer.snapshot().fans, reading: reading), elapsed: 3, writer: writer)
        XCTAssertEqual(writer.targets, [2300, 2484])
        reading.temperatures[.gpu] = 80
        try session.update(FanSnapshot(fans: writer.snapshot().fans, reading: reading), elapsed: 3.4, writer: writer)
        XCTAssertEqual(writer.targets, [2750, 2970])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testCurveFallsBackToDieAndStillRequiresValidRawSensors() throws {
        let writer = TestFanWriter()
        let sample = writer.snapshot(cpu: 80)
        let session = FanSession(plan: FanPlan(mode: .curve))
        var reading = sample.reading
        reading.cpuProbes = CPUProbeSummary([0, 52, .infinity])
        XCTAssertEqual(try session.preflight(FanSnapshot(fans: sample.fans, reading: reading)), [2750, 2970])
        reading.cpuProbes = CPUProbeSummary([65, 75])
        reading.temperatures[.cpu] = nil
        XCTAssertThrowsError(try session.preflight(FanSnapshot(fans: sample.fans, reading: reading))) {
            XCTAssertEqual($0 as? FanStop, .missing)
        }
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testCurveKeepsAdjustingPastFifteenMinutesAndHoldsLastPointAtHighTemperature() throws {
        let writer = TestFanWriter()
        var plan = FanPlan(mode: .curve)
        plan.curve = try XCTUnwrap(FanCurve(arguments: [63, 1900, 65, 2000, 75, 2600, 80, 2800, 90, 3000]))
        var session = FanSession(plan: try XCTUnwrap(FanPlan(arguments: plan.arguments)))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        XCTAssertEqual(writer.targets, [2600, 2808])
        try session.update(writer.snapshot(cpu: 85), elapsed: 900, writer: writer)
        XCTAssertEqual(writer.targets, [2900, 3132])
        try session.update(writer.snapshot(cpu: 40, gpu: 63), elapsed: 3600, writer: writer)
        XCTAssertEqual(writer.targets, [2900, 3132])
        try session.update(writer.snapshot(cpu: 40, gpu: 63), elapsed: 3602, writer: writer)
        XCTAssertEqual(writer.targets, [1900, 2052]) // GPU is warmer at 63°C.
        try session.update(writer.snapshot(cpu: 65), elapsed: 86_400, writer: writer)
        XCTAssertEqual(writer.targets, [2000, 2160])
        try session.update(writer.snapshot(cpu: 95), elapsed: 86_401, writer: writer)
        XCTAssertEqual(writer.targets, [3000, 3240])
        try session.update(writer.snapshot(cpu: 101), elapsed: 86_402, writer: writer)
        XCTAssertEqual(writer.targets, [3000, 3240])
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testCurveRespectsStartingFloorAndDoesNotRestartOnItsOwn() throws {
        let writer = TestFanWriter()
        var plan = FanPlan(mode: .curve)
        plan.curve = try XCTUnwrap(FanCurve(arguments: [63, 1500, 80, 3000]))
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(cpu: 80), elapsed: 0, writer: writer)
        try session.update(writer.snapshot(cpu: 63), elapsed: 1, writer: writer)
        try session.update(writer.snapshot(cpu: 63), elapsed: 3, writer: writer)
        XCTAssertEqual(writer.targets, [1700, 1836])
        writer.modes[0] = 0
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 950, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .changed)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testCurvePointEditingClampsSnapsAndPreservesOrdering() throws {
        var curve = FanCurve()
        XCTAssertEqual(curve.points.count, 6)
        curve.move(2, temperature: 99, rpm: 4000)
        XCTAssertEqual(curve.points[2], .init(temperature: 73, rpm: 2500))
        curve.move(2, temperature: 40, rpm: 1500)
        XCTAssertEqual(curve.points[2], .init(temperature: 67, rpm: 2050))
        curve.move(2, temperature: 71, rpm: 2226)
        XCTAssertEqual(curve.points[2], .init(temperature: 71, rpm: 2250))
        for _ in 0..<9 {
            _ = curve.insert(after: 1)
            XCTAssertEqual(FanCurve(arguments: curve.arguments), curve)
        }
        XCTAssertEqual(curve.points.count, 8)
        XCTAssertNil(curve.insert(after: 0))
        for _ in 0..<9 { curve.remove(at: 0) }
        XCTAssertEqual(curve.points.count, 2)
        curve.move(0, temperature: -20, rpm: 900)
        curve.move(1, temperature: 110, rpm: 5300)
        XCTAssertEqual(curve.arguments, [63, 1350, 90, 5000])
        XCTAssertEqual(curve.rpm(at: 20), 1350)
        XCTAssertEqual(curve.rpm(at: 76.5), 3200)
        XCTAssertEqual(curve.rpm(at: 100), 5000)
    }

    func testCurveAndManualExcludeZeroAndRespectRunningMinimum() throws {
        var curve = FanCurve()
        curve.move(0, temperature: 20, rpm: 0)
        XCTAssertEqual(curve.points[0], .init(temperature: 63, rpm: 1350))
        XCTAssertEqual(curve.rpmRange(at: 0).lowerBound, 1350)
        XCTAssertEqual(curve.temperatureRange(at: 0).lowerBound, 63)
        XCTAssertEqual(curve.insert(after: 1), 2)
        for value in stride(from: 30.0, through: 100, by: 0.1) {
            let rpm = curve.rpm(at: value)
            XCTAssertTrue((1350...5000).contains(rpm) && rpm.isMultiple(of: 50))
        }
        for rpm in 0..<1350 {
            XCTAssertNil(FanPlan(arguments: [1, rpm]))
            XCTAssertNil(FanPlan(arguments: [2, 63, rpm, 90, 4000]))
        }
        for temperature in 40..<63 {
            XCTAssertNil(FanPlan(arguments: [2, temperature, 1350, 90, 4000]))
        }
    }

    func testManualStartsAtLinkedMinimumAndHasNoCurveThreshold() throws {
        let plan = FanPlan(mode: .manual)
        XCTAssertEqual(plan.manualRPM, 1350)
        XCTAssertEqual(plan.targets(at: 55), [1350, 1458])
        let writer = TestFanWriter()
        writer.minimums = [1350, 1458]
        writer.targets = [1350, 1458]
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(cpu: 55), elapsed: 0, writer: writer)
        XCTAssertEqual(writer.writes, [1350, 1458])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testCurveWaitsUntil63ThenReleasesBelow63() throws {
        let plan = try XCTUnwrap(FanPlan(arguments: [2, 63, 1350, 70, 2300, 90, 4000]))
        let writer = TestFanWriter()
        writer.minimums = [1350, 1458]
        writer.targets = [1350, 1458]
        var session = FanSession(plan: plan)
        XCTAssertEqual(plan.targets(at: 63, minimumFirstRPM: 1700), [1700, 1836])
        XCTAssertThrowsError(try session.update(writer.snapshot(cpu: 62.99, gpu: 49), elapsed: 0, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .idle)
        }
        XCTAssertThrowsError(try session.preflight(writer.snapshot(cpu: 49, gpu: 62.99), resuming: true)) {
            XCTAssertEqual($0 as? FanStop, .idle)
        }
        XCTAssertTrue(session.owned.isEmpty)
        XCTAssertEqual(writer.modes, [0, 0])
        XCTAssertTrue(writer.writes.isEmpty)
        XCTAssertThrowsError(try session.preflight(writer.snapshot(cpu: 63, gpu: 48, actual: 400), resuming: true)) {
            XCTAssertEqual($0 as? FanStop, .stalled)
        }
        let warm = writer.snapshot(cpu: 49, gpu: 63)
        XCTAssertEqual(try session.preflight(warm, resuming: true), [1350, 1458])
        try session.update(warm, elapsed: 0, writer: writer)
        try session.update(writer.snapshot(cpu: 63, gpu: 48), elapsed: 1, writer: writer)
        XCTAssertThrowsError(try session.update(writer.snapshot(cpu: 62.99, gpu: 50), elapsed: 2, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .idle)
        }
        XCTAssertEqual(writer.writes, [1350, 1458])
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
    }

    func testFirmwareParkIsIdleOnlyForCurveAndNeverMasksForeignControlOrMissingSensors() throws {
        let writer = TestFanWriter()
        var session = FanSession(plan: FanPlan(mode: .curve))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        writer.modes = [3, 3]
        writer.targets = [0, 0]
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 1, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .idle)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertTrue(writer.releases.isEmpty)
        XCTAssertEqual(writer.writes, [2500, 2700])
        for mode in FanPlan.Mode.allCases {
            XCTAssertThrowsError(try FanSession(plan: FanPlan(mode: mode)).preflight(writer.snapshot())) {
                XCTAssertEqual($0 as? FanStop, mode == .curve ? .idle : .busy)
            }
        }
        let idle = try XCTUnwrap(FanPlan(arguments: [2, 63, 1350, 80, 2800]))
        XCTAssertThrowsError(try FanSession(plan: idle).preflight(writer.snapshot(cpu: .nan))) {
            XCTAssertEqual($0 as? FanStop, .missing)
        }
        writer.modes = [1, 3]
        XCTAssertThrowsError(try FanSession(plan: idle).preflight(writer.snapshot(cpu: 50))) {
            XCTAssertEqual($0 as? FanStop, .busy)
        }
    }

    func testIdleNeedsVerifiedReleaseAndDoesNotScheduleFaultRetries() {
        XCTAssertFalse(FanStop.idle.isFault)
        XCTAssertFalse(FanControlState.running.shouldRetry(.idle))
        XCTAssertEqual(FanControlState.running.afterRelease(.idle, automatic: true), .idle)
        XCTAssertEqual(FanControlState.running.afterRelease(.idle, automatic: false), .off)
        XCTAssertEqual(FanControlState.stopping.afterRelease(.idle, automatic: true), .off)
        XCTAssertTrue(FanControlState.idle.enabled)
        XCTAssertTrue(FanControlState.idle.canEdit)
        XCTAssertTrue(FanControlState.idle.shouldRetry(.missing))
    }

    func testInsertingNearCrowdedPointsUsesClosestGapOrExtendsCurve() throws {
        var curve = FanCurve()
        curve.move(3, temperature: 77, rpm: 2650)
        XCTAssertEqual(curve.insert(after: 3), 3)
        XCTAssertEqual(curve.points[3].temperature, 73)
        XCTAssertEqual(FanCurve(arguments: curve.arguments), curve)

        var low = try XCTUnwrap(FanCurve(arguments: [63, 1500, 65, 1800]))
        XCTAssertEqual(low.insert(after: 0), 2)
        XCTAssertEqual(low.points.last, .init(temperature: 70, rpm: 1800))
        var high = try XCTUnwrap(FanCurve(arguments: [88, 2800, 90, 3000]))
        XCTAssertEqual(high.insert(after: 1), 0)
        XCTAssertEqual(high.points.first, .init(temperature: 83, rpm: 2800))
    }

    func testCurveRejectsInvalidPoints() {
        for values in [[63, 1800], [63, 1500, 75], [62, 1500, 70, 2200], [63, 1500, 91, 3000],
                       [65, 1500, 65, 2400], [65, 1500, 66, 2400], [70, 2000, 65, 3000],
                       [65, 2000, 70, 1900], [63, 1825, 85, 3000], [63, 950, 85, 3000],
                       [65, 1500, 80, Int.max], Array(repeating: 1, count: 18)] {
            XCTAssertNil(FanCurve(arguments: values))
        }
    }

    @MainActor
    func testSavedCurveReplacesLowPointsAndPreservesHigherSettings() throws {
        let suite = "CurveTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([40, 0, 50, 0, 60, 0, 70, 2300, 80, 3000, 90, 4000], forKey: "fanCurvePoints")
        let controller = FanController(defaults: defaults)
        let expected = [63, 1350, 70, 2300, 80, 3000, 90, 4000]
        XCTAssertEqual(controller.plan.curve.arguments, expected)
        XCTAssertEqual(defaults.array(forKey: "fanCurvePoints") as? [Int], expected)
        XCTAssertEqual(FanController(defaults: defaults).plan.curve.arguments, expected)
        XCTAssertNil(FanCurve(arguments: [40, 1200, 50, 1000], migratingSavedCurve: true))
        XCTAssertNil(FanCurve(arguments: [40, 1251, 50, 1450], migratingSavedCurve: true))
        XCTAssertFalse(controller.enabled)
    }

    func testMigrationRespectsPointSpacingAndAlwaysLeavesAnEditableCurve() throws {
        let examples = [
            ([40, 0, 50, 0], [63, 1350, 90, 1350]),
            ([60, 1800, 63, 1950], [63, 1950, 90, 1950]),
            ([61, 1350, 64, 1800, 77, 2300], [64, 1800, 77, 2300]),
            ([60, 1800, 65, 2050, 90, 4000], [63, 1800, 65, 2050, 90, 4000]),
            ([63, 1000, 65, 1300, 90, 4000], [63, 1350, 65, 1350, 90, 4000]),
            ([63, 0, 65, 0, 75, 2250], [63, 1350, 65, 1350, 75, 2250])
        ]
        for (saved, expected) in examples {
            let migrated = try XCTUnwrap(FanCurve(arguments: saved, migratingSavedCurve: true))
            XCTAssertEqual(migrated.arguments, expected)
            XCTAssertEqual(FanCurve(arguments: migrated.arguments), migrated)
        }
    }

    @MainActor
    func testSavedCurveKeepsItsPreviousPeakUntilEdited() throws {
        let suite = "CurveTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = [63, 1350, 80, 3000, 90, 4000]
        defaults.set(saved, forKey: "fanCurvePoints")
        let controller = FanController(defaults: defaults)
        XCTAssertEqual(controller.plan.curve.arguments, saved)
        controller.plan.mode = .curve
        XCTAssertEqual(controller.plan.targets(at: 90), [4000, 4320])
        XCTAssertEqual(defaults.array(forKey: "fanCurvePoints") as? [Int], saved)
        controller.plan.curve.move(2, temperature: 90, rpm: 4950)
        XCTAssertEqual(controller.plan.curve.arguments, [63, 1350, 80, 3000, 90, 4950])
        XCTAssertFalse(controller.enabled)
    }

    @MainActor
    func testCurvePersistsWithoutStartingFans() throws {
        let suite = "CurveTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = FanController(defaults: defaults)
        controller.plan.curve.move(0, temperature: 45, rpm: 0)
        controller.plan.curve.move(2, temperature: 71, rpm: 2350)
        controller.plan.curve.move(5, temperature: 88, rpm: 5000)
        XCTAssertEqual(controller.plan.curve.points.last?.rpm, 5000)
        let restored = FanController(defaults: defaults)
        XCTAssertEqual(restored.plan.curve, controller.plan.curve)
        XCTAssertFalse(restored.busy)
        for mode in FanPlan.Mode.allCases {
            restored.plan.mode = mode
            XCTAssertFalse(restored.enabled)
            XCTAssertEqual(restored.state, .off)
        }
        defaults.set([46, 5000, 80, -5], forKey: "fanCurvePoints")
        XCTAssertEqual(FanController(defaults: defaults).plan.curve, FanCurve())
    }

    func testUnexpectedStopsRetryOnlyWhileControlIsRequested() {
        for state in [FanControlState.running, .pausing, .switching] {
            for reason in [FanStop.heartbeatTimeout, .linkClosed, .invalidHeartbeat, .loopDelayed, .watchdogLost,
                           .helperUnavailable, .sleep, .changed, .stalled, .missing, .higher, .settling, .busy, .refused] {
                XCTAssertTrue(state.shouldRetry(reason))
            }
            XCTAssertFalse(state.shouldRetry(.finished))
            XCTAssertFalse(state.shouldRetry(.switching))
        }
        for state in [FanControlState.off, .stopping, .recovering] {
            XCTAssertFalse(state.shouldRetry(.heartbeatTimeout))
            XCTAssertFalse(state.shouldRetry(.linkClosed))
        }
        XCTAssertTrue(FanControlState.waiting.enabled)
        XCTAssertFalse(FanControlState.waiting.canEdit)
    }

    @MainActor
    func testTimingFaultsRetryInFifteenSecondsOnlyAfterConfirmedRelease() async throws {
        for reason in [FanStop.loopDelayed, .heartbeatTimeout] {
            for automatic in [true, false] {
                let seconds = automatic ? 15 : 300
                let retry = FanRetry { delay in XCTAssertEqual(delay, .seconds(seconds)) }
                var fired = false
                let before = Date.now
                let next = retry.schedule(after: reason, automatic: automatic) { fired = true }
                XCTAssertGreaterThanOrEqual(next, before.addingTimeInterval(TimeInterval(seconds)))
                XCTAssertLessThanOrEqual(next, Date.now.addingTimeInterval(TimeInterval(seconds)))
                for _ in 0..<100 where !fired { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(fired)
            }
        }
    }

    @MainActor
    func testOtherFaultsAndWakeKeepFiveMinuteDelay() {
        let retry = FanRetry()
        defer { retry.cancel() }
        for reason in [FanStop.changed, .busy, .stalled, .missing, .watchdogLost, .restoreFailed,
                       .linkClosed, .linkFailed, .invalidHeartbeat, .helperUnavailable, .sleep,
                       .refused, .higher, .settling, .unsupported] {
            let before = Date.now
            let next = retry.schedule(after: reason, automatic: true) { XCTFail("Unexpected retry") }
            XCTAssertEqual(next.timeIntervalSince(before), 300, accuracy: 1, reason.rawValue)
        }
    }

    @MainActor
    func testRetriesContinueAtFiveMinuteIntervalsPastFifteenMinutes() async throws {
        let retry = FanRetry { delay in XCTAssertEqual(delay, .seconds(300)) }
        var attempts = 0
        for expected in 1...4 {
            retry.schedule(after: .busy, automatic: true) { attempts += 1 }
            for _ in 0..<100 where attempts < expected { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(attempts, expected)
        }
    }

    @MainActor
    func testOnlyOneRetryFiresAndCancellationPreventsAStaleAttempt() async throws {
        let retry = FanRetry { delay in
            XCTAssertEqual(delay, .seconds(300))
            try await Task.sleep(for: .milliseconds(10))
        }
        var attempts = 0
        retry.schedule(after: .busy, automatic: true) { XCTFail("Replaced retry fired") }
        retry.schedule(after: .busy, automatic: true) {
            attempts += 1
            // A blocked retry must wait the entire interval again.
            retry.schedule(after: .stalled, automatic: true) { attempts += 1 }
        }
        for _ in 0..<100 where attempts < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(attempts, 2)
        retry.schedule(after: .busy, automatic: true) { attempts += 1 }
        retry.cancel()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testQuickRetryCanBeCancelledOrReplacedByWake() async throws {
        let retry = FanRetry { _ in try await Task.sleep(for: .milliseconds(10)) }
        retry.schedule(after: .loopDelayed, automatic: true) { XCTFail("Cancelled retry fired") }
        retry.cancel()
        retry.schedule(after: .heartbeatTimeout, automatic: true) { XCTFail("Replaced retry fired") }
        var attempts = 0
        let next = retry.schedule(after: .sleep, automatic: true) { attempts += 1 }
        XCTAssertEqual(next.timeIntervalSinceNow, 300, accuracy: 1)
        for _ in 0..<100 where attempts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(attempts, 1)
    }

    func testRetryRequiresBothFansToBeTracking() throws {
        let writer = TestFanWriter()
        XCTAssertTrue(writer.snapshot().fansResponding)
        XCTAssertFalse(writer.snapshot(actual: 0).fansResponding)
        XCTAssertFalse(writer.snapshot(actual: 1449).fansResponding)
        XCTAssertFalse(FanSnapshot(fans: [], reading: SensorReading()).fansResponding)
        writer.modes[0] = 1
        XCTAssertThrowsError(try FanSession(plan: FanPlan()).preflight(writer.snapshot())) {
            XCTAssertEqual($0 as? FanStop, .busy)
        }
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testStartCommandsRequireZeroElapsedTimeForAllModes() throws {
        let id = UUID()
        let encoder = JSONEncoder()
        for mode in FanPlan.Mode.allCases {
            let arguments = FanPlan(mode: mode).arguments
            let valid = FanCommand.start(id, arguments)
            XCTAssertEqual(FanCommand.decode(try encoder.encode(valid)), valid)
            for elapsed in [-1, 1, 899, 900, Int.max] {
                let payload = try encoder.encode(FanCommand.start(id, arguments, elapsed: elapsed))
                XCTAssertNil(FanCommand.decode(payload))
            }
        }
    }

    func testHeartbeatTimeoutAndPeerClosureHaveSeparateReasons() throws {
        let app = try XCTUnwrap(FanLink())
        let peer = try XCTUnwrap(FanLink(id: app.id, appPID: getpid(), appUID: getuid()))
        XCTAssertTrue(app.pulse(plan: FanPlan(mode: .curve), expectedUID: getuid()))
        XCTAssertTrue(peer.receive(timeout: 100))
        XCTAssertNil(peer.receiveFailure)
        XCTAssertFalse(peer.receive(timeout: 25))
        XCTAssertEqual(peer.receiveFailure, .heartbeatTimeout)
        app.disconnect()
        XCTAssertFalse(peer.receive(timeout: 100))
        XCTAssertEqual(peer.receiveFailure, .linkClosed)
    }

    func testFanReportKeepsTriggerAndBothSpeedsWhileLogRotates() throws {
        let sample = TestFanWriter().snapshot()
        let report = FanReport(.heartbeatTimeout, details: "sincePulseMs=1500 \(sample.diagnostics)")
        let decoded = try XCTUnwrap(FanReport.decode(report.reply))
        XCTAssertEqual(decoded.reason, .heartbeatTimeout)
        XCTAssertTrue(decoded.details.contains("CPU=75.0"))
        XCTAssertTrue(decoded.details.contains("fan1=1700.0/1700.0RPM"))
        XCTAssertTrue(decoded.details.contains("fan2=1800.0/1800.0RPM"))
        XCTAssertEqual(FanReport.decode("busy")?.reason, .busy)
        XCTAssertNil(FanReport.decode("invalid"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = FanLog(directory: folder, limit: 100)
        for reason in [FanStop.stopped, .finished, .sleep, .switching] {
            log.record(reason, "routine")
        }
        log.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.file.path))
        log.record(.linkClosed, "first")
        log.record(decoded.reason, decoded.details)
        log.record(.stalled, "retryAttempt=true")
        log.flush()
        let last = try String(contentsOf: log.file, encoding: .utf8)
        let previous = try String(contentsOf: log.file.appendingPathExtension("1"), encoding: .utf8)
        XCTAssertTrue(last.contains("reason=stalled retryAttempt=true"))
        XCTAssertTrue(previous.contains("sincePulseMs=1500"))
        XCTAssertFalse(previous.contains("first"))
        let permissions = try FileManager.default.attributesOfItem(atPath: log.file.path)[.posixPermissions]
        XCTAssertEqual(permissions as? Int, 0o600)
    }

    func testOnlyExplicitHandoffCanContinueAfterVerifiedRelease() {
        for state: FanControlState in [.off, .running, .switching, .recovering, .stopping] {
            XCTAssertEqual(state.enabled, state == .running || state == .switching)
            XCTAssertEqual(state.afterRelease(.switching, automatic: true), state == .switching ? .running : .off)
            XCTAssertEqual(state.afterRelease(.switching, automatic: false), .off)
            for reason: FanStop? in [nil, .finished, .stopped, .missing, .higher, .changed,
                                    .restoreFailed, .stalled, .refused, .unsupported, .busy] {
                XCTAssertEqual(state.afterRelease(reason, automatic: true), .off)
            }
        }
    }

    func testLiveManualEditsPreserveFloorAndRespectSystemTakeoverAfterFifteenMinutes() throws {
        let writer = TestFanWriter()
        var manual = try XCTUnwrap(FanPlan(arguments: [1, 2500]))
        var session = FanSession(plan: manual)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        manual.manualRPM = 1500
        try session.update(writer.snapshot(), elapsed: 899, writer: writer, livePlan: manual)
        XCTAssertEqual(writer.targets, [1700, 1836])
        manual.manualRPM = 2800
        try session.update(writer.snapshot(), elapsed: 900, writer: writer, livePlan: manual)
        XCTAssertEqual(writer.targets, [2800, 3024])
        manual.manualRPM = 1350
        try session.update(writer.snapshot(), elapsed: 3600, writer: writer, livePlan: manual)
        XCTAssertEqual(writer.targets, [1700, 1836])
        writer.modes = [3, 3]
        writer.targets = [0, 0]
        XCTAssertThrowsError(try session.update(writer.snapshot(actual: 1700), elapsed: 3601, writer: writer)) {
            XCTAssertEqual($0 as? FanStop, .changed)
        }
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [3, 3])
        XCTAssertEqual(writer.targets, [0, 0])
    }

    func testLiveCurveEditsAndModeChangesAcrossAuthenticatedLink() throws {
        let app = try XCTUnwrap(FanLink())
        let peer = try XCTUnwrap(FanLink(id: app.id, appPID: getpid(), appUID: getuid()))
        let writer = TestFanWriter()
        var plan = FanPlan(mode: .curve)
        var session = FanSession(plan: plan)
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        XCTAssertTrue(app.pulse(plan: plan, expectedUID: getuid()))
        plan.curve.move(3, temperature: 75, rpm: 2700)
        _ = plan.curve.insert(after: 0)
        _ = plan.curve.insert(after: 3)
        XCTAssertTrue(app.pulse(plan: plan, expectedUID: getuid()))
        XCTAssertTrue(peer.receive(timeout: 100))
        XCTAssertEqual(peer.receivedPlan, plan)
        try session.update(writer.snapshot(), elapsed: 901, writer: writer, livePlan: peer.receivedPlan)
        XCTAssertEqual(writer.targets, [2700, 2916])
        XCTAssertTrue(app.pulse(plan: FanPlan(mode: .boost), expectedUID: getuid()))
        XCTAssertTrue(peer.receive(timeout: 100))
        let writes = writer.writes
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 902, writer: writer, livePlan: peer.receivedPlan)) {
            XCTAssertEqual($0 as? FanStop, .switching)
        }
        XCTAssertEqual(writer.writes, writes)
        XCTAssertTrue(session.restore(writer, pause: {}))
        XCTAssertEqual(writer.modes, [0, 0])
        XCTAssertFalse(peer.receive(timeout: 20))
        XCTAssertNil(peer.receivedPlan)
    }

    func testRejectsBadLiveSettingsAndAllowsHighTemperatureDuringModeSwitch() throws {
        let app = try XCTUnwrap(FanLink())
        let peer = try XCTUnwrap(FanLink(id: app.id, appPID: getpid(), appUID: getuid()))
        var invalid = FanPlan(mode: .manual)
        invalid.manualRPM = 5001
        XCTAssertTrue(app.pulse(plan: invalid, expectedUID: getuid()))
        XCTAssertFalse(peer.receive(timeout: 100))
        XCTAssertEqual(peer.receiveFailure, .invalidHeartbeat)
        XCTAssertNil(peer.receivedPlan)
        let writer = TestFanWriter()
        var session = FanSession(plan: try XCTUnwrap(FanPlan(arguments: [1, 2500])))
        try session.update(writer.snapshot(), elapsed: 0, writer: writer)
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 1, writer: writer, livePlan: invalid)) {
            XCTAssertEqual($0 as? FanStop, .refused)
        }
        XCTAssertThrowsError(try session.update(writer.snapshot(cpu: 96), elapsed: 2, writer: writer,
                                                 livePlan: FanPlan(mode: .curve))) {
            XCTAssertEqual($0 as? FanStop, .switching)
        }
        writer.modes[0] = 0
        XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 3, writer: writer,
                                                 livePlan: FanPlan(mode: .curve))) {
            XCTAssertEqual($0 as? FanStop, .changed)
        }
        XCTAssertEqual(writer.writes, [2500, 2700])
        XCTAssertTrue(session.restore(writer, pause: {}))
    }

    func testPartialWritesAndFalseSuccessAreReversible() throws {
        for scenario in 0...2 {
            let writer = TestFanWriter()
            if scenario == 0 { writer.rejectTarget = 1 }
            if scenario == 1 { writer.rejectMode = 1 }
            if scenario == 2 { writer.ignoreTarget = true }
            var session = FanSession(plan: FanPlan())
            if scenario == 2 {
                try session.update(writer.snapshot(), elapsed: 0, writer: writer)
                XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 2, writer: writer))
            } else {
                XCTAssertThrowsError(try session.update(writer.snapshot(), elapsed: 0, writer: writer))
            }
            writer.failRestore = true
            XCTAssertFalse(session.restore(writer, pause: {}))
            writer.failRestore = false
            XCTAssertTrue(session.restore(writer, pause: {}))
            XCTAssertEqual(writer.modes, [0, 0])
        }
    }

    func testSpeedDriftMissingTelemetryAndFirmwareTakeoverEndActiveSessions() throws {
        for reason: FanStop in [.stalled, .missing, .changed] {
            let writer = TestFanWriter()
            var session = FanSession(plan: FanPlan())
            try session.update(writer.snapshot(), elapsed: 0, writer: writer)
            if reason == .changed { writer.modes[0] = 3 }
            let next = writer.snapshot(cpu: reason == .missing ? 0 : 100, actual: reason == .stalled ? 1800 : nil)
            XCTAssertThrowsError(try session.update(next, elapsed: 7, writer: writer)) {
                XCTAssertEqual($0 as? FanStop, reason)
            }
            XCTAssertTrue(session.restore(writer, pause: {}))
            XCTAssertEqual(writer.modes, reason == .changed ? [3, 0] : [0, 0])
        }
    }

    func testLocalLinkRejectsWrongProcessAndDetectsLostHeartbeat() throws {
        let app = try XCTUnwrap(FanLink())
        let peer = try XCTUnwrap(FanLink(id: app.id, appPID: getpid(), appUID: getuid()))
        XCTAssertTrue(app.pulse(expectedUID: getuid()))
        XCTAssertTrue(peer.receive(timeout: 100))
        XCTAssertFalse(peer.receive(timeout: 20))
        app.disconnect()
        XCTAssertFalse(peer.receive(timeout: 100))
        let other = try XCTUnwrap(FanLink())
        XCTAssertNil(FanLink(id: other.id, appPID: getpid() + 1, appUID: getuid()))
    }
}

final class DriveVisibilityTests: XCTestCase {
    @MainActor
    func testHiddenDrivesPreserveTotalsAndRestoreAcrossReconnect() throws {
        let suite = "StorageWidgetTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppearanceStore(defaults: defaults)
        let id = Drive.PreferenceID.uuid(UUID())
        func drive(_ disk: String, _ key: Drive.PreferenceID) -> Drive {
            Drive(id: disk, preferenceID: key, name: disk, location: .externalDrive,
                  pools: [], isStartup: false, sharesAPFSSpace: false)
        }
        let first = drive("disk1", id), second = drive("disk2", .attachment(50))
        let drives = [first, second]
        model.display.showsCombinedStorage = true
        model.includeInCombinedStorage(false, drive: first)
        model.showDrive(false, drive: first)
        XCTAssertEqual(model.display.visibleDrives(drives), [second])
        XCTAssertFalse(WidgetGrid(drives: drives, display: model.display).showsSummary)
        model.showDrive(false, drive: second)
        let only = WidgetGrid(drives: drives, display: model.display)
        XCTAssertTrue(only.sensorsOnly && only.hasSensors)
        XCTAssertFalse(only.sensorsBesideDrive || only.showsSensorStrip)
        XCTAssertEqual(only.width, 184)
        let reopened = AppearanceStore(defaults: defaults)
        XCTAssertEqual(reopened.display.visibleDrives([drive("disk7", id), second]), [second])
        reopened.showDrive(true, drive: first)
        XCTAssertTrue(first.isExcluded(by: reopened.display.excludedDriveIDs))
        XCTAssertTrue(WidgetGrid(drives: drives, display: reopened.display).showsSummary)
        reopened.display.showsDrives = false
        let hidden = AppearanceStore(defaults: defaults).display
        XCTAssertTrue(WidgetGrid(drives: drives, display: hidden).sensorsOnly)
        XCTAssertTrue(hidden.visibleDrives(drives).isEmpty)
        XCTAssertFalse(WidgetGrid(drives: [], display: WidgetDisplay()).sensorsOnly)
    }
}
