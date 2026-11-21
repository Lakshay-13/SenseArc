import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WallpaperPalette {
    private struct Bucket {
        var count = 0
        var red = 0
        var green = 0
        var blue = 0

        mutating func add(red: UInt8, green: UInt8, blue: UInt8) {
            count += 1
            self.red += Int(red)
            self.green += Int(green)
            self.blue += Int(blue)
        }

        var color: RGBColor {
            RGBColor(red: UInt8(red / count), green: UInt8(green / count), blue: UInt8(blue / count))
        }

        var score: Double {
            let high = max(red, green, blue)
            let low = min(red, green, blue)
            let saturation = Double(high - low) / Double(max(high, 1))
            let brightness = Double(high) / Double(count * 255)
            // Near-black and near-white pixels are less useful as a default usage-bar accent.
            let midtoneWeight = 0.04 + pow(sin(.pi * brightness), 2)
            return Double(count).squareRoot() * (0.35 + saturation) * midtoneWeight
        }
    }

    static func sample(_ url: URL) async -> [RGBColor] {
        let size = 48
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            let index = CGImageSourceGetPrimaryImageIndex(source)
            if let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
                return colors(in: image, size: size)
            }
        }

        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true else { return [] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: size, height: size)
        generator.appliesPreferredTrackTransform = true
        guard let frame = try? await generator.image(at: .zero) else { return [] }
        return colors(in: frame.image, size: size)
    }

    private static func colors(in image: CGImage, size: Int) -> [RGBColor] {
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: space, bitmapInfo: bitmap),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))

        var buckets: [Int: Bucket] = [:]
        for offset in stride(from: 0, to: size * size * 4, by: 4) where pixels[offset + 3] >= 224 {
            let red = pixels[offset]
            let green = pixels[offset + 1]
            let blue = pixels[offset + 2]
            let key = Int(red / 32) << 6 | Int(green / 32) << 3 | Int(blue / 32)
            buckets[key, default: Bucket()].add(red: red, green: green, blue: blue)
        }

        let ranked = buckets.values.sorted { first, second in
            first.score == second.score ? first.color.value < second.color.value : first.score > second.score
        }
        var result: [RGBColor] = []
        for bucket in ranked {
            let color = bucket.color
            guard result.allSatisfy({ squaredDistance(from: $0, to: color) >= 52 * 52 }) else { continue }
            result.append(color)
            if result.count == 5 { break }
        }
        return result
    }

    private static func squaredDistance(from first: RGBColor, to second: RGBColor) -> Int {
        let red = Int(first.red) - Int(second.red)
        let green = Int(first.green) - Int(second.green)
        let blue = Int(first.blue) - Int(second.blue)
        return red * red + green * green + blue * blue
    }
}
