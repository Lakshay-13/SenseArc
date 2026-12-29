import AppKit

// Run from the repository root after changing SenseArcGlyph in SenseArcMark.swift.
// swiftc -parse-as-library StorageWidget/SenseArcMark.swift scripts/RenderIcon.swift -o .build/render-icon
@main
struct RenderIcon {
    static func main() throws {
        let assets = URL(fileURLWithPath: "StorageWidget/SenseArc.icon/Assets", isDirectory: true)
        let size = 1024
        for part in SenseArcGlyph.Part.allCases {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                               bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else {
                throw CocoaError(.fileWriteUnknown)
            }
            let bounds = CGRect(x: 0, y: 0, width: size, height: size)
            context.clear(bounds)
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(SenseArcGlyph.path(for: part, in: bounds.insetBy(dx: 122, dy: 122)))
            context.fillPath()
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: assets.appendingPathComponent(part.rawValue + ".png"), options: .atomic)
        }
    }
}
