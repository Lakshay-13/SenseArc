import AppKit
import SwiftUI

enum SenseArcGlyph {
    enum Part: String, CaseIterable {
        case upper = "Upper"
        case lower = "Lower"
        case signal = "Signal"
    }

    // Normalized geometry shared by the widget, menu bar and Icon Composer layers.
    static func path(for part: Part, in bounds: CGRect) -> CGPath {
        let path = CGMutablePath()
        switch part {
        case .upper, .lower:
            let start: CGFloat = part == .upper ? 209 : 29
            path.addArc(center: CGPoint(x: 0.5, y: 0.5), radius: 0.346,
                        startAngle: start * .pi / 180, endAngle: (start + 122) * .pi / 180,
                        clockwise: false)
        case .signal:
            path.move(to: CGPoint(x: 0.11, y: 0.5))
            path.addLine(to: CGPoint(x: 0.24, y: 0.5))
            path.addCurve(to: CGPoint(x: 0.39, y: 0.34),
                          control1: CGPoint(x: 0.325, y: 0.5), control2: CGPoint(x: 0.32, y: 0.34))
            path.addCurve(to: CGPoint(x: 0.61, y: 0.66),
                          control1: CGPoint(x: 0.48, y: 0.34), control2: CGPoint(x: 0.52, y: 0.66))
            path.addCurve(to: CGPoint(x: 0.76, y: 0.5),
                          control1: CGPoint(x: 0.68, y: 0.66), control2: CGPoint(x: 0.675, y: 0.5))
            path.addLine(to: CGPoint(x: 0.89, y: 0.5))
        }
        let shape = path.copy(strokingWithWidth: part == .signal ? 0.093 : 0.103,
                              lineCap: .round, lineJoin: .round, miterLimit: 1)
        let size = min(bounds.width, bounds.height)
        var transform = CGAffineTransform(a: size, b: 0, c: 0, d: size,
                                          tx: bounds.midX - size / 2, ty: bounds.midY - size / 2)
        return shape.copy(using: &transform) ?? shape
    }

    @MainActor
    static func statusImage() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for part in Part.allCases {
                context.addPath(path(for: part, in: bounds))
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SenseArc"
        return image
    }
}

struct SenseArcMark: View {
    let accent: Color

    var body: some View {
        Canvas { context, size in
            for part in SenseArcGlyph.Part.allCases {
                let path = SenseArcGlyph.path(for: part, in: CGRect(origin: .zero, size: size))
                let color: Color = switch part {
                case .upper: accent
                case .lower: accent.opacity(0.7)
                case .signal: .primary
                }
                context.fill(Path(path), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
