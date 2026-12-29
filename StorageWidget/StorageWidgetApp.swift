import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class StorageWidgetApp: NSObject, NSApplicationDelegate, NSOpenSavePanelDelegate, NSMenuDelegate {
    private let storage = StorageMonitor()
    private let sensors = SensorMonitor()
    private let appearance = AppearanceStore()
    private let loginItem = LoginItem()
    private var desktop: DesktopPanel!
    private var appearanceWindow: NSPanel?
    private var statusItem: NSStatusItem?
    private var visibilityItem: NSMenuItem?
    private var loginMenuItem: NSMenuItem?
    private var layoutObservation: AnyCancellable?
    private var notifications: [(NotificationCenter, NSObjectProtocol)] = []
    private var timers: [Timer] = []
    private var placement = WidgetPlacement.load()

    static func main() {
        let app = NSApplication.shared
        let delegate = StorageWidgetApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureDesktop()
        configureMenu()
        setWidgetVisible(UserDefaults.standard.object(forKey: "widgetVisible") as? Bool ?? true)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification] {
            observe(workspace, name: name) { $0.storage.scheduleScan() }
        }
        observe(workspace, name: NSWorkspace.activeSpaceDidChangeNotification) { $0.refreshAppearance() }
        observe(workspace, name: NSWorkspace.willSleepNotification) { $0.sensors.setActive(false) }
        observe(workspace, name: NSWorkspace.didWakeNotification) {
            $0.sensors.setActive($0.desktop.isVisible && $0.appearance.display.showsSensors)
        }
        observe(.default, name: NSColor.systemColorsDidChangeNotification) { $0.appearance.refreshTheme() }
        observe(.default, name: NSApplication.didChangeScreenParametersNotification) {
            $0.fitWidget(to: $0.widgetLayout)
            $0.refreshAppearance()
        }

        repeatEvery(20) { $0.storage.scanNow() }
        repeatEvery(5) { $0.refreshAppearance() }
        refreshAppearance()
        storage.start()
        do {
            try loginItem.configureIfNeeded()
        } catch {
            NSLog("Could not register DiskArc for login: %@", error.localizedDescription)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        storage.stop()
        sensors.setActive(false)
        for (center, token) in notifications { center.removeObserver(token) }
        timers.forEach { $0.invalidate() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        setWidgetVisible(true)
        return true
    }

    private func configureDesktop() {
        let grid = widgetLayout
        let panel = DesktopPanel(contentRect: NSRect(x: 0, y: 0, width: grid.width, height: grid.height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("storage-desktop-widget")
        panel.title = "DiskArc"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        // DesktopPanel handles dragging. System moves must never overwrite the saved placement.
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.onDragEnd = { [weak self] in
            guard let self, let screen = desktop.screen ?? NSScreen.screens.first else { return }
            setPlacement(WidgetPlacement(frame: desktop.frame, in: screen.visibleFrame,
                                         secondaryDisplay: screen.secondaryDisplayID))
        }

        let hosting = DesktopHostingView(rootView: WidgetView(storage: storage, appearance: appearance, sensors: sensors) { [weak self] in
            self?.showAppearance()
        })
        hosting.sizingOptions = []
        panel.contentView = hosting
        desktop = panel
        layoutObservation = storage.$reading.combineLatest(appearance.$display).sink { [weak self] reading, display in
            guard let self else { return }
            let layout = WidgetGrid(driveCount: reading.drives.count, display: display)
            sensors.setActive(desktop.isVisible && display.showsSensors)
            if placement == nil, reading.status == .ready {
                placement = initialPlacement(for: layout)
                placement?.save()
            }
            fitWidget(to: layout)
        }
    }

    private var widgetLayout: WidgetGrid {
        WidgetGrid(driveCount: storage.reading.drives.count, display: appearance.display)
    }

    private func initialPlacement(for layout: WidgetGrid) -> WidgetPlacement {
        // Convert older absolute positions only once the widget has its real size.
        guard let saved = UserDefaults.standard.string(forKey: "widgetTopLeft") else { return WidgetPlacement() }
        let point = NSPointFromString(saved)
        let rect = NSRect(x: point.x, y: point.y - layout.height, width: layout.width, height: layout.height)
        let center = NSPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else { return WidgetPlacement() }
        return WidgetPlacement(frame: rect, in: screen.visibleFrame, secondaryDisplay: screen.secondaryDisplayID)
    }

    private func setPlacement(_ newPlacement: WidgetPlacement) {
        placement = newPlacement
        newPlacement.save()
        fitWidget(to: widgetLayout)
        refreshAppearance()
    }

    private func fitWidget(to layout: WidgetGrid) {
        guard !desktop.isDraggingWidget, let screen = screenForWidget else { return }
        let frame = (placement ?? WidgetPlacement()).frame(for: layout, in: screen.visibleFrame)
        if frame != desktop.frame { desktop.setFrame(frame, display: true) }
    }

    private var screenForWidget: NSScreen? {
        if let id = placement?.secondaryDisplay {
            return NSScreen.screens.first { $0.secondaryDisplayID == id } ?? NSScreen.screens.first
        }
        return NSScreen.screens.first
    }

    private func configureMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = DiskArcGlyph.statusImage()
        item.button?.toolTip = "DiskArc"

        let menu = NSMenu()
        menu.delegate = self
        let visibility = menu.addItem(withTitle: "Hide Desktop Widget", action: #selector(toggleVisibility), keyEquivalent: "")
        visibility.target = self
        visibilityItem = visibility
        menu.addItem(withTitle: "Move to Top Right", action: #selector(moveToTopRight), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Appearance…", action: #selector(showAppearance), keyEquivalent: ",").target = self
        if loginItem.isInstalled {
            loginMenuItem = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
            loginMenuItem?.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DiskArc", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard let loginMenuItem else { return }
        let status = loginItem.status
        loginMenuItem.state = status == .enabled ? .on : .off
        loginMenuItem.title = status == .enabled || status == .notRegistered
            ? "Open at Login" : "Manage Login Items in System Settings…"
    }

    @objc private func toggleLoginItem() {
        do {
            try loginItem.toggle()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "DiskArc couldn’t change Open at Login."
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func toggleVisibility() {
        setWidgetVisible(!desktop.isVisible)
    }

    @objc private func moveToTopRight() {
        setPlacement(WidgetPlacement())
        setWidgetVisible(true)
    }

    private func setWidgetVisible(_ visible: Bool) {
        if visible {
            fitWidget(to: widgetLayout)
            desktop.orderFrontRegardless()
        } else {
            desktop.orderOut(nil)
        }
        visibilityItem?.title = visible ? "Hide Desktop Widget" : "Show Desktop Widget"
        sensors.setActive(visible && appearance.display.showsSensors)
        UserDefaults.standard.set(visible, forKey: "widgetVisible")
    }

    @objc private func showAppearance() {
        let window = appearanceWindow ?? makeAppearanceWindow()
        appearanceWindow = window
        refreshAppearance()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeAppearanceWindow() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: AppearanceView.windowSize),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "DiskArc Appearance"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: AppearanceView(
            appearance: appearance,
            storage: storage,
            widgetScreen: { [weak self] in self?.screenForWidget },
            chooseWallpaperFile: { [weak self] in self?.chooseWallpaperFile() }
        ))
        panel.center()
        return panel
    }

    private func chooseWallpaperFile() {
        guard let window = appearanceWindow, let wallpaperURL = appearance.activeWallpaperURL else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image, .movie]
        picker.directoryURL = wallpaperURL.deletingLastPathComponent()
        picker.message = "Select \(wallpaperURL.lastPathComponent) to sample your wallpaper."
        picker.prompt = "Sample Colors"
        picker.delegate = self
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = picker.url else { return }
            appearance.selectWallpaperFile(url, screen: screenForWidget)
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard url.standardizedFileURL == appearance.activeWallpaperURL else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSLocalizedDescriptionKey: "Select the current wallpaper file."])
        }
    }

    private func refreshAppearance() {
        appearance.refreshTheme()
        appearance.refreshWallpaper(for: screenForWidget)
    }

    private func observe(_ center: NotificationCenter, name: Notification.Name,
                         handle: @escaping @MainActor @Sendable (StorageWidgetApp) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { handle(self) } }
        }
        notifications.append((center, token))
    }

    private func repeatEvery(_ seconds: TimeInterval, action: @escaping @MainActor @Sendable (StorageWidgetApp) -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }
}

private final class DesktopHostingView: NSHostingView<WidgetView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
