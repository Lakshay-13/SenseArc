import SwiftUI

struct WidgetView: View {
    @ObservedObject var storage: StorageMonitor
    @ObservedObject var appearance: AppearanceStore
    let sensors: SensorMonitor
    let showAppearance: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var drives: [Drive] { appearance.display.visibleDrives(storage.reading.drives) }
    private var accent: Color { appearance.accent.color }
    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        GeometryReader { proxy in
            let layout = WidgetGrid(drives: storage.reading.drives, display: appearance.display)
            let available = max(0, proxy.size.height - layout.surroundingHeight)
            VStack(spacing: WidgetGrid.spacing) {
                header
                HStack(spacing: WidgetGrid.spacing) {
                    if layout.sensorsOnly {
                        SensorView(monitor: sensors, accent: accent, compact: false, standalone: true)
                            .frame(height: available)
                    } else if drives.isEmpty {
                        emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if layout.gridHeight > available + 0.5 {
                        ScrollView { grid(layout) }
                            .scrollIndicators(.hidden)
                            .frame(height: available)
                    } else {
                        grid(layout)
                    }
                    if layout.sensorsBesideDrive {
                        SensorView(monitor: sensors, accent: accent, compact: appearance.display.gaugeStyle == .bar)
                            .frame(width: WidgetGrid.cardWidth, height: available)
                    }
                }
                if layout.showsSummary {
                    CombinedStorageView(drives: drives, display: appearance.display, accent: accent)
                }
                if layout.showsSensorStrip {
                    SensorView(monitor: sensors, accent: accent, compact: false, isStrip: true)
                        .frame(height: WidgetGrid.sensorStripHeight)
                }
            }
            .padding(WidgetGrid.padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { surface }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                SenseArcMark(accent: accent)
                    .frame(width: 24, height: 24)
                Text("SenseArc")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize()
            Spacer(minLength: 5)
            if storage.reading.status == .unavailable && !drives.isEmpty {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .help("Showing the last reading. The next scan will retry.")
                    .accessibilityLabel("Showing the last reading")
            } else if drives.count > 1 {
                Text("\(drives.count) drives")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("drive-count")
            }
            Button(action: showAppearance) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: WidgetGrid.settingsWidth, height: WidgetGrid.headerHeight)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("Appearance")
            .accessibilityLabel("Appearance")
            .accessibilityIdentifier("widget-appearance")
        }
        .frame(height: WidgetGrid.headerHeight)
    }

    private func grid(_ layout: WidgetGrid) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: WidgetGrid.spacing), count: layout.columns),
                  spacing: WidgetGrid.spacing) {
            ForEach(drives) { drive in
                DriveUsageView(drive: drive, display: appearance.display, accent: accent)
                    .frame(height: layout.driveHeight)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if storage.reading.status == .loading {
                ProgressView().controlSize(.small)
                Text("Reading drives…")
            } else {
                Image(systemName: "externaldrive")
                    .font(.system(size: 22))
                Text(storage.reading.status == .ready ? "No drives connected" : "Couldn’t read drives")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return shape
            .fill(isDark ? Color(red: 0.078, green: 0.095, blue: 0.11) : Color(white: 0.965))
            .overlay {
                shape.fill(LinearGradient(colors: [accent.opacity(isDark ? 0.12 : 0.16), .clear],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { shape.strokeBorder(.primary.opacity(isDark ? 0.15 : 0.10)) }
            .allowsHitTesting(false)
    }
}

private struct DriveUsageView: View {
    let drive: Drive
    let display: WidgetDisplay
    let accent: Color

    private var isBar: Bool { display.gaugeStyle == .bar }

    var body: some View {
        VStack(alignment: isBar ? .leading : .center, spacing: 9) {
            title
            if let space = drive.space {
                gauge(for: space)
                HStack(alignment: .top, spacing: 4) {
                    StorageMetric(bytes: space.used, label: "Used", alignment: .leading,
                                  percentage: display.showsPercentages ? space.usedPercent : nil)
                    Spacer(minLength: 0)
                    StorageMetric(bytes: space.free, label: "Free", alignment: .trailing,
                                  percentage: display.showsPercentages ? space.freePercent : nil)
                }
            } else {
                Text("Space unavailable")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: isBar ? .leading : .center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive-\(drive.id)")
    }

    private var title: some View {
        HStack(spacing: 7) {
            if isBar { driveIcon(size: 17) }
            VStack(alignment: isBar ? .leading : .center, spacing: 2) {
                Text(drive.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(drive.name)
                Text(drive.sharesAPFSSpace ? "\(drive.location.label) · Shared" : drive.location.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(drive.sharesAPFSSpace ? "Space is shared across physical drives" : drive.location.label)
            }
        }
    }

    @ViewBuilder
    private func gauge(for space: DriveSpace) -> some View {
        if isBar {
            UsageBar(fraction: space.usedFraction, accent: accent)
        } else {
            UsageRing(fraction: space.usedFraction, accent: accent, style: display.gaugeStyle, lineWidth: 7)
                .overlay { driveIcon(size: 22) }
                .frame(width: 76, height: 76)
        }
    }

    private func driveIcon(size: CGFloat) -> some View {
        Image(systemName: drive.location.symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private struct CombinedStorageView: View {
    let drives: [Drive]
    let display: WidgetDisplay
    let accent: Color

    var body: some View {
        let summary = CombinedStorage(drives: drives, excluding: display.excludedDriveIDs)
        let coverage: String? = if summary.measuredDrives < summary.includedDrives {
            "\(summary.measuredDrives) of \(summary.includedDrives) included drives measured"
        } else if summary.includedDrives > 0 && summary.includedDrives < drives.count {
            "\(summary.includedDrives) of \(drives.count) drives included"
        } else {
            nil
        }
        VStack(spacing: 7) {
            Divider()
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Combined storage")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let coverage {
                        Text(coverage)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let space = summary.space {
                    if display.gaugeStyle == .bar {
                        UsageBar(fraction: space.usedFraction, accent: accent).frame(width: 42)
                    } else {
                        UsageRing(fraction: space.usedFraction, accent: accent, style: display.gaugeStyle, lineWidth: 3)
                            .frame(width: 24, height: 24)
                    }
                }
            }
            .frame(height: 24)

            if let space = summary.space {
                HStack(alignment: .top, spacing: 4) {
                    StorageMetric(bytes: space.total, label: "Total", alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StorageMetric(bytes: space.used, label: "Used", alignment: .center,
                                  percentage: display.showsPercentages ? space.usedPercent : nil)
                        .frame(maxWidth: .infinity)
                    StorageMetric(bytes: space.free, label: "Free", alignment: .trailing,
                                  percentage: display.showsPercentages ? space.freePercent : nil)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                Text(summary.includedDrives == 0 ? "No drives included" : "Space unavailable")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: WidgetGrid.summaryHeight, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("combined-storage")
    }
}

private struct StorageMetric: View {
    let bytes: UInt64
    let label: String
    let alignment: HorizontalAlignment
    var percentage: Int? = nil

    var body: some View {
        let value = Self.format(bytes)
        let percent = percentage.map { (Double($0) / 100).formatted(.percent.precision(.fractionLength(0))) }
        let caption = percent.map { "\(label) · \($0)" } ?? label
        return VStack(alignment: alignment, spacing: 3) {
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(caption)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percent.map { "\(label) \(value), \($0)" } ?? "\(label) \(value)")
    }

    private static func format(_ bytes: UInt64) -> String {
        let units: [(size: UInt64, label: String)] = [
            (1_000_000_000_000_000_000, "EB"),
            (1_000_000_000_000_000, "PB"),
            (1_000_000_000_000, "TB"),
            (1_000_000_000, "GB"),
            (1_000_000, "MB"),
            (1_000, "KB")
        ]
        let unit = units.first { bytes >= $0.size } ?? (1, "B")
        let fractionDigits = unit.size >= 1_000_000_000_000 ? 2 : 1
        let value = (Double(bytes) / Double(unit.size)).formatted(.number.precision(.fractionLength(0...fractionDigits)))
        return "\(value) \(unit.label)"
    }
}

private struct UsageRing: View {
    let fraction: Double
    let accent: Color
    let style: GaugeStyle
    let lineWidth: CGFloat

    var body: some View {
        let sweep: CGFloat = style == .arc ? 0.8 : 1
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        ZStack {
            Circle().trim(from: 0, to: sweep).stroke(.primary.opacity(0.14), style: stroke)
            if fraction > 0 {
                Circle().trim(from: 0, to: sweep * CGFloat(fraction)).stroke(accent, style: stroke)
            }
        }
        .rotationEffect(.degrees(style == .arc ? 126 : -90))
        .padding(lineWidth / 2)
        .accessibilityHidden(true)
    }
}

struct UsageBar: View {
    let fraction: Double
    let accent: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14))
                Capsule()
                    .fill(accent)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
