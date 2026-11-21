import AppKit
import SwiftUI

enum DiskArcGlyph {
    enum Part: String, CaseIterable {
        case usedArc = "Used Arc"
        case freeArc = "Free Arc"
        case drive = "Drive"
    }

    static func path(for part: Part, in bounds: CGRect) -> CGPath {
        let shape: CGPath
        switch part {
        case .usedArc: shape = arc(from: 128, to: 307)
        case .freeArc: shape = arc(from: 328, to: 412)
        case .drive: shape = drive()
        }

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
                context.drawPath(using: .eoFill)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DiskArc"
        return image
    }

    private static func arc(from start: CGFloat, to end: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 0.5, y: 0.5), radius: 0.367,
                    startAngle: start * .pi / 180, endAngle: end * .pi / 180, clockwise: false)
        return path.copy(strokingWithWidth: 0.095, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    private static func drive() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0.382, y: 0.395))
        path.addLine(to: CGPoint(x: 0.618, y: 0.395))
        path.addQuadCurve(to: CGPoint(x: 0.65, y: 0.411), control: CGPoint(x: 0.64, y: 0.395))
        path.addLine(to: CGPoint(x: 0.706, y: 0.505))
        path.addQuadCurve(to: CGPoint(x: 0.715, y: 0.538), control: CGPoint(x: 0.715, y: 0.523))
        path.addLine(to: CGPoint(x: 0.715, y: 0.574))
        path.addQuadCurve(to: CGPoint(x: 0.68, y: 0.609), control: CGPoint(x: 0.715, y: 0.609))
        path.addLine(to: CGPoint(x: 0.32, y: 0.609))
        path.addQuadCurve(to: CGPoint(x: 0.285, y: 0.574), control: CGPoint(x: 0.285, y: 0.609))
        path.addLine(to: CGPoint(x: 0.285, y: 0.538))
        path.addQuadCurve(to: CGPoint(x: 0.294, y: 0.505), control: CGPoint(x: 0.285, y: 0.523))
        path.addLine(to: CGPoint(x: 0.35, y: 0.411))
        path.addQuadCurve(to: CGPoint(x: 0.382, y: 0.395), control: CGPoint(x: 0.36, y: 0.395))
        path.closeSubpath()
        path.addRoundedRect(in: CGRect(x: 0.347, y: 0.53, width: 0.162, height: 0.03),
                            cornerWidth: 0.015, cornerHeight: 0.015)
        path.addEllipse(in: CGRect(x: 0.614, y: 0.522, width: 0.046, height: 0.046))
        return path
    }
}

struct DiskArcMark: View {
    let accent: Color

    var body: some View {
        Canvas { context, size in
            for part in DiskArcGlyph.Part.allCases {
                let path = DiskArcGlyph.path(for: part, in: CGRect(origin: .zero, size: size))
                let color: Color = switch part {
                case .usedArc: accent
                case .freeArc: .primary.opacity(0.38)
                case .drive: .primary
                }
                context.fill(Path(path), with: .color(color), style: FillStyle(eoFill: true))
            }
        }
        .accessibilityHidden(true)
    }
}
