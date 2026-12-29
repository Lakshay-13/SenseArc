import AppKit

struct WidgetPlacement: Codable, Equatable {
    // A nil display follows the primary screen, including when docking the Mac.
    var secondaryDisplay: String?
    var fromRight = true
    var fromTop = true
    var horizontalGap: CGFloat = 120
    var verticalGap: CGFloat = 12

    init() {}

    init(frame: CGRect, in visible: CGRect, secondaryDisplay: String? = nil) {
        self.secondaryDisplay = secondaryDisplay
        fromRight = frame.midX > visible.midX
        fromTop = frame.midY >= visible.midY
        horizontalGap = max(0, fromRight ? visible.maxX - frame.maxX : frame.minX - visible.minX)
        verticalGap = max(0, fromTop ? visible.maxY - frame.maxY : frame.minY - visible.minY)
    }

    func frame(for layout: WidgetGrid, in visible: CGRect) -> CGRect {
        let width = min(layout.width, visible.width)
        let height = min(layout.height, visible.height)
        let x = fromRight ? visible.maxX - horizontalGap - width : visible.minX + horizontalGap
        let y = fromTop ? visible.maxY - verticalGap - height : visible.minY + verticalGap
        return CGRect(x: min(max(x, visible.minX), visible.maxX - width),
                      y: min(max(y, visible.minY), visible.maxY - height), width: width, height: height)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? PropertyListEncoder().encode(self) {
            defaults.set(data, forKey: "widgetPlacement")
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> WidgetPlacement? {
        guard let data = defaults.data(forKey: "widgetPlacement") else { return nil }
        return try? PropertyListDecoder().decode(Self.self, from: data)
    }
}

extension NSScreen {
    var secondaryDisplayID: String? {
        guard self != NSScreen.screens.first,
              let id = deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

final class DesktopPanel: NSPanel {
    var onDragEnd: (() -> Void)?
    private var grabPoint: NSPoint?
    private(set) var isDraggingWidget = false

    // SwiftUI content can consume background drags. Handle the drag at the panel
    // and pass the Appearance button and scroll events through to SwiftUI.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let point = event.locationInWindow
            let button = NSRect(x: frame.width - WidgetGrid.padding - WidgetGrid.settingsWidth,
                                y: frame.height - WidgetGrid.padding - WidgetGrid.headerHeight,
                                width: WidgetGrid.settingsWidth, height: WidgetGrid.headerHeight)
            if button.contains(point) {
                super.sendEvent(event)
            } else {
                grabPoint = point
            }
        case .leftMouseDragged:
            guard let grabPoint else {
                super.sendEvent(event)
                return
            }
            let point = convertPoint(toScreen: event.locationInWindow)
            isDraggingWidget = true
            setFrameOrigin(NSPoint(x: point.x - grabPoint.x, y: point.y - grabPoint.y))
        case .leftMouseUp where grabPoint != nil:
            grabPoint = nil
            if isDraggingWidget {
                isDraggingWidget = false
                onDragEnd?()
            }
        default:
            super.sendEvent(event)
        }
    }
}
