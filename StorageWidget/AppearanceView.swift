import SwiftUI

struct AppearanceView: View {
    static let windowSize = CGSize(width: 394, height: 444)

    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var storage: StorageMonitor
    @ObservedObject var fans: FanController
    let widgetScreen: () -> NSScreen?
    let chooseWallpaperFile: () -> Void

    @State private var hex = ""
    @State private var showsDriveSelection = false

    private var drives: [Drive] { storage.reading.drives }

    private var visibleDrives: [Drive] { appearance.display.visibleDrives(drives) }
    private var sensorsOnly: Bool { WidgetGrid(drives: drives, display: appearance.display).sensorsOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Settings", selection: $fans.showingControls) {
                Text("Widget").tag(false)
                Text("Fan control").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if fans.showingControls {
                FanControlView(fans: fans)
            } else {
                widgetSettings
            }
        }
        .padding(22)
        .frame(width: Self.windowSize.width, height: fans.showingControls ? nil : Self.windowSize.height,
               alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { hex = appearance.customColor.hex }
        .onChange(of: appearance.customColor) { _, color in hex = color.hex }
    }

    private var widgetSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            displayOptions
            Divider()

            Text("Accent color")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            Picker("Color source", selection: source) {
                ForEach(ColorSource.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("color-source")

            Group {
                switch appearance.source {
                case .theme:
                    Text("Follows the macOS accent color.").foregroundStyle(.secondary)
                case .wallpaper:
                    wallpaperColors
                case .custom:
                    customColor
                }
            }
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)

            Divider()

            HStack(spacing: 12) {
                SenseArcMark(accent: appearance.accent.color)
                    .frame(width: 21, height: 21)
                UsageBar(fraction: 0.68, accent: appearance.accent.color)
                Text(appearance.accent.hex)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Accent \(appearance.accent.hex)")
                    .accessibilityIdentifier("accent-hex")
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var displayOptions: some View {
        let canCombine = visibleDrives.count >= WidgetDisplay.minimumCombinedDriveCount
        return VStack(alignment: .leading, spacing: 10) {
            Text("Display")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 16) {
                Toggle("Show drives", isOn: $appearance.display.showsDrives)
                    .accessibilityIdentifier("show-drives")
                Toggle("Fans, temperatures and power", isOn: sensorsOnly ? .constant(true) : $appearance.display.showsSensors)
                    .disabled(sensorsOnly)
                    .accessibilityIdentifier("show-sensors")
            }
            .toggleStyle(.checkbox)

            Picker("Gauge style", selection: $appearance.display.gaugeStyle) {
                ForEach(GaugeStyle.allCases, id: \.self) { style in
                    Text(style.rawValue).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(sensorsOnly)
            .accessibilityIdentifier("gauge-style")

            HStack(spacing: 16) {
                Toggle("Combined storage", isOn: canCombine ? $appearance.display.showsCombinedStorage : .constant(false))
                    .disabled(!canCombine)
                    .accessibilityIdentifier("show-combined-storage")
                Toggle("Show percentages", isOn: $appearance.display.showsPercentages)
                    .disabled(sensorsOnly)
                    .accessibilityIdentifier("show-percentages")
            }
            .toggleStyle(.checkbox)

            HStack(spacing: 10) {
                Button("Choose drives…") { showsDriveSelection.toggle() }
                    .disabled(drives.isEmpty || !appearance.display.showsDrives)
                    .accessibilityIdentifier("choose-total-drives")
                    .popover(isPresented: $showsDriveSelection, arrowEdge: .bottom) {
                        driveSelection
                    }
                Text(sensorsOnly ? "Sensors only" : "\(visibleDrives.count) of \(drives.count) drives shown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var driveSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Drives")
                Spacer()
                Text("Show").frame(width: 50)
                Text("Total").frame(width: 50)
            }
            .font(.headline)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(drives) { drive in
                        let shown = !drive.isExcluded(by: appearance.display.hiddenDriveIDs)
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(drive.name).lineLimit(1)
                                Text(driveDetails(drive)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Show \(drive.name)", isOn: Binding(
                                get: { !drive.isExcluded(by: appearance.display.hiddenDriveIDs) },
                                set: { appearance.showDrive($0, drive: drive) }
                            ))
                            .frame(width: 50)
                            .accessibilityIdentifier("show-drive-\(drive.id)")
                            Toggle("Include \(drive.name) in total", isOn: Binding(
                                get: { shown && !drive.isExcluded(by: appearance.display.excludedDriveIDs) },
                                set: { appearance.includeInCombinedStorage($0, drive: drive) }
                            ))
                            .disabled(!shown)
                            .frame(width: 50)
                            .accessibilityIdentifier("include-drive-\(drive.id)")
                        }
                        .frame(height: 38)
                        .disabled(drive.preferenceID == nil)
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                    }
                }
            }
            .frame(height: 38 * CGFloat(min(drives.count, 6)))
            Text("Hidden drives stay mounted and are left out of the total.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 322)
    }

    private func driveDetails(_ drive: Drive) -> String {
        if drive.preferenceID == nil { return "Drive identifier unavailable" }
        if drives.contains(where: { $0.id != drive.id && $0.name == drive.name }) {
            return "\(drive.location.label) · \(drive.id)"
        }
        return drive.location.label
    }

    private var source: Binding<ColorSource> {
        Binding(get: { appearance.source }, set: { appearance.selectSource($0, screen: widgetScreen()) })
    }

    private var wallpaperColors: some View {
        Group {
            if appearance.isSamplingWallpaper {
                ProgressView("Sampling wallpaper…").controlSize(.small)
            } else if appearance.needsWallpaperFileSelection {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Select your wallpaper to sample its colors.").foregroundStyle(.secondary)
                    Button("Choose Wallpaper File…", action: chooseWallpaperFile)
                }
            } else if appearance.palette.isEmpty {
                Text("Wallpaper sampling is unavailable. Using the theme accent.")
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(Array(appearance.palette.enumerated()), id: \.offset) { index, color in
                        let selected = appearance.selectedWallpaperColor == color
                        Button {
                            appearance.selectWallpaperColor(at: index)
                        } label: {
                            Circle()
                                .fill(color.color)
                                .overlay { Circle().strokeBorder(.primary.opacity(0.24)) }
                                .frame(width: 25, height: 25)
                                .padding(3)
                                .background {
                                    Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5)
                                }
                        }
                        .buttonStyle(.plain)
                        .help(color.hex)
                        .accessibilityLabel("Wallpaper color \(color.hex)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("wallpaper-swatch-\(index)")
                    }
                }
            }
        }
    }

    private var customColor: some View {
        HStack(spacing: 10) {
            ColorPicker("Choose custom color", selection: Binding(
                get: { appearance.customColor.color },
                set: { color in
                    if let rgb = RGBColor(color: NSColor(color)) { appearance.setCustomColor(rgb) }
                }
            ), supportsOpacity: false)
            .labelsHidden()
            TextField("#RRGGBB", text: $hex)
                .font(.system(.body, design: .monospaced))
                .frame(width: 92)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Hex color")
                .accessibilityIdentifier("custom-hex")
                .onSubmit(applyHex)
            Button("Apply", action: applyHex)
                .disabled(RGBColor(hex: hex) == nil)
        }
    }

    private func applyHex() {
        guard let color = RGBColor(hex: hex) else { return }
        appearance.setCustomColor(color)
        hex = color.hex
    }
}
