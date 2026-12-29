import AppKit
import Combine
import SwiftUI

struct RGBColor: Hashable, Sendable {
    let value: UInt32

    init(_ value: UInt32) {
        self.value = value & 0xFF_FF_FF
    }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.init(UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
    }

    init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? trimmed.dropFirst() : trimmed[...]
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16) else { return nil }
        self.init(value)
    }

    init?(color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> UInt8 {
            UInt8((min(max(value, 0), 1) * 255).rounded())
        }
        self.init(red: channel(srgb.redComponent), green: channel(srgb.greenComponent), blue: channel(srgb.blueComponent))
    }

    var red: UInt8 { UInt8(truncatingIfNeeded: value >> 16) }
    var green: UInt8 { UInt8(truncatingIfNeeded: value >> 8) }
    var blue: UInt8 { UInt8(truncatingIfNeeded: value) }
    var hex: String { String(format: "#%06X", value) }

    var color: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}

enum ColorSource: String, CaseIterable {
    case theme = "Theme"
    case wallpaper = "Wallpaper"
    case custom = "Custom"

    func accent(theme: RGBColor, wallpaper: RGBColor?, custom: RGBColor) -> RGBColor {
        switch self {
        case .theme: theme
        case .wallpaper: wallpaper ?? theme
        case .custom: custom
        }
    }
}

@MainActor
final class AppearanceStore: ObservableObject {
    private struct Wallpaper: Equatable {
        let url: URL?
        let modified: Date?
        let fill: RGBColor?
    }

    @Published private(set) var source: ColorSource
    @Published private(set) var customColor: RGBColor
    @Published var display: WidgetDisplay {
        didSet {
            defaults.set(display.gaugeStyle.rawValue, forKey: "gaugeStyle")
            defaults.set(display.showsCombinedStorage, forKey: "showsCombinedStorage")
            defaults.set(display.showsPercentages, forKey: "showsPercentages")
            defaults.set(display.showsSensors, forKey: "showsSensors")
            defaults.set(display.showsDrives, forKey: "showsDrives")
            if display.hiddenDriveIDs != oldValue.hiddenDriveIDs {
                saveIDs(display.hiddenDriveIDs, key: "hiddenDriveUUIDs")
            }
            if display.excludedDriveIDs != oldValue.excludedDriveIDs {
                saveIDs(display.excludedDriveIDs, key: "excludedDriveUUIDs")
            }
        }
    }
    @Published private(set) var themeColor = AppearanceStore.systemAccent
    @Published private(set) var palette: [RGBColor] = []
    @Published private(set) var wallpaperIndex: Int
    @Published private(set) var isSamplingWallpaper = false
    @Published private(set) var needsWallpaperFileSelection = false

    private let defaults: UserDefaults
    private var wallpaper: Wallpaper?
    private var paletteTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        source = defaults.string(forKey: "colorSource").flatMap(ColorSource.init(rawValue:)) ?? .theme
        customColor = defaults.string(forKey: "customColor").flatMap(RGBColor.init(hex:)) ?? RGBColor(0x5BBAD4)
        func storedIDs(_ key: String) -> Set<Drive.PreferenceID> {
            Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)).map(Drive.PreferenceID.uuid))
        }
        display = WidgetDisplay(
            gaugeStyle: defaults.string(forKey: "gaugeStyle").flatMap(GaugeStyle.init(rawValue:)) ?? .bar,
            showsCombinedStorage: defaults.bool(forKey: "showsCombinedStorage"),
            showsPercentages: defaults.bool(forKey: "showsPercentages"),
            showsSensors: defaults.bool(forKey: "showsSensors"),
            excludedDriveIDs: storedIDs("excludedDriveUUIDs"),
            showsDrives: defaults.object(forKey: "showsDrives") as? Bool ?? true,
            hiddenDriveIDs: storedIDs("hiddenDriveUUIDs")
        )
        wallpaperIndex = defaults.integer(forKey: "wallpaperIndex")
    }

    static var systemAccent: RGBColor { RGBColor(color: .controlAccentColor) ?? RGBColor(0x007AFF) }

    private func saveIDs(_ ids: Set<Drive.PreferenceID>, key: String) {
        let uuids = ids.compactMap { id -> String? in
            if case .uuid(let value) = id { return value.uuidString }
            return nil
        }
        defaults.set(uuids.sorted(), forKey: key)
    }

    func showDrive(_ visible: Bool, drive: Drive) {
        guard let id = drive.preferenceID else { return }
        if visible { display.hiddenDriveIDs.remove(id) }
        else { display.hiddenDriveIDs.insert(id) }
    }

    var selectedWallpaperColor: RGBColor? {
        palette.indices.contains(wallpaperIndex) ? palette[wallpaperIndex] : palette.first
    }

    var accent: RGBColor {
        source.accent(theme: themeColor, wallpaper: selectedWallpaperColor, custom: customColor)
    }

    var activeWallpaperURL: URL? { wallpaper?.url }

    func includeInCombinedStorage(_ included: Bool, drive: Drive) {
        guard let id = drive.preferenceID else { return }
        if included {
            display.excludedDriveIDs.remove(id)
        } else {
            display.excludedDriveIDs.insert(id)
        }
    }

    func selectSource(_ source: ColorSource, screen: NSScreen?) {
        self.source = source
        defaults.set(source.rawValue, forKey: "colorSource")
        if source == .wallpaper {
            if palette.isEmpty && !isSamplingWallpaper { wallpaper = nil }
            refreshWallpaper(for: screen)
        }
    }

    func setCustomColor(_ color: RGBColor) {
        guard color != customColor else { return }
        customColor = color
        defaults.set(color.hex, forKey: "customColor")
    }

    func selectWallpaperColor(at index: Int) {
        guard palette.indices.contains(index) else { return }
        wallpaperIndex = index
        defaults.set(index, forKey: "wallpaperIndex")
    }

    func selectWallpaperFile(_ url: URL, screen: NSScreen?) {
        defaults.set(url.standardizedFileURL.path, forKey: "selectedWallpaperPath")
        wallpaper = nil
        refreshWallpaper(for: screen)
    }

    func refreshTheme() {
        let color = Self.systemAccent
        if color != themeColor { themeColor = color }
    }

    func refreshWallpaper(for screen: NSScreen?) {
        guard source == .wallpaper, let screen else { return }
        let workspace = NSWorkspace.shared
        let url = workspace.desktopImageURL(for: screen)?.standardizedFileURL
        let fill = url == nil ? workspace.desktopImageOptions(for: screen)?[.fillColor] as? NSColor : nil
        let needsSelection = url.map { requiresSelection(for: $0) } ?? false
        let candidate = Wallpaper(
            url: url,
            modified: needsSelection ? nil : try? url?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
            fill: fill.flatMap(RGBColor.init(color:))
        )
        guard wallpaper != candidate else { return }
        wallpaper = candidate
        paletteTask?.cancel()
        needsWallpaperFileSelection = needsSelection

        guard let url, url.isFileURL, !needsSelection else {
            palette = candidate.fill.map { [$0] } ?? []
            isSamplingWallpaper = false
            return
        }

        isSamplingWallpaper = true
        paletteTask = Task { [weak self] in
            let colors = await Task.detached(priority: .utility) { await WallpaperPalette.sample(url) }.value
            guard !Task.isCancelled, let self else { return }
            palette = colors
            isSamplingWallpaper = false
        }
    }

    private func requiresSelection(for url: URL) -> Bool {
        guard url.isFileURL, defaults.string(forKey: "selectedWallpaperPath") != url.path else { return false }
        let files = FileManager.default
        var protectedPaths = ["/Volumes", files.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents").path]
        for directory in [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory] {
            if let path = files.urls(for: directory, in: .userDomainMask).first?.path {
                protectedPaths.append(path)
            }
        }
        return protectedPaths.contains { url.path.hasPrefix($0 + "/") }
    }
}
