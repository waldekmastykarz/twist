import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum Exporter {
    /// Whether Twist can write this format back.
    public static func canWrite(_ type: UTType) -> Bool {
        let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return writable.contains(type.identifier)
    }

    /// Writes the `crop` region (canvas pixels, y down) of `image` to `url` in `type`, preserving bit depth,
    /// colour profile and metadata from `source`.
    public static func write(_ image: RotatedImage, crop: CGRect, source: SourceImage, type: UTType, to url: URL) throws {
        guard let cgImage = makeImage(image, crop: crop, deep: source.bitsPerComponent > 8,
                                      allowAlpha: supportsAlpha(type))
        else { throw TwistError.unwritable("The image couldn’t be prepared for saving.") }

        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw TwistError.unwritable("Twist can’t save \(type.localizedDescription ?? "this kind of") images.") }
        CGImageDestinationAddImage(dest, cgImage, metadata(from: source.properties) as CFDictionary)
        guard CGImageDestinationFinalize(dest)
        else { throw TwistError.unwritable("“\(url.lastPathComponent)” couldn’t be written.") }
    }

    /// Replaces the file at `url` atomically, keeping the previous contents in the system's version history.
    public static func overwrite(_ image: RotatedImage, crop: CGRect, source: SourceImage) throws {
        let url = source.url
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString)-\(url.lastPathComponent)")
        do {
            try write(image, crop: crop, source: source, type: source.type, to: temp)
            _ = try? NSFileVersion.addOfItem(at: url, withContentsOf: url, options: [])
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    static func supportsAlpha(_ type: UTType) -> Bool {
        !(type.conforms(to: .jpeg) || type.conforms(to: .bmp))
    }

    static func makeImage(_ image: RotatedImage, crop: CGRect, deep: Bool, allowAlpha: Bool) -> CGImage? {
        let r = crop.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isEmpty else { return nil }
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        let src = image.pixels, sw = image.width

        var opaque = true
        if allowAlpha {
            outer: for y in y0..<(y0 + h) {
                for x in x0..<(x0 + w) where src[(y * sw + x) * 4 + 3] < 0.9999 {
                    opaque = false
                    break outer
                }
            }
        }
        let keepAlpha = allowAlpha && !opaque

        let bytesPerComponent = deep ? 2 : 1
        let bytesPerRow = w * 4 * bytesPerComponent
        let maxValue: Float = deep ? 65535 : 255
        let data = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * h, alignment: 16)

        DispatchQueue.concurrentPerform(iterations: h) { j in
            let row = data + j * bytesPerRow
            for i in 0..<w {
                let s = ((y0 + j) * sw + x0 + i) * 4
                let a = src[s + 3]
                var rgb = (src[s], src[s + 1], src[s + 2])
                var outA: Float = 1
                if keepAlpha {
                    if a > 0 { rgb = (rgb.0 / a, rgb.1 / a, rgb.2 / a) } else { rgb = (0, 0, 0) }
                    outA = a
                } else {
                    // Flatten over white (only the expanded corners are ever transparent).
                    let k = 1 - a
                    rgb = (rgb.0 + k, rgb.1 + k, rgb.2 + k)
                }
                @inline(__always) func store(_ value: Float, _ c: Int) {
                    let v = (min(max(value, 0), 1) * maxValue).rounded()
                    if deep {
                        row.storeBytes(of: UInt16(v), toByteOffset: (i * 4 + c) * 2, as: UInt16.self)
                    } else {
                        row.storeBytes(of: UInt8(v), toByteOffset: i * 4 + c, as: UInt8.self)
                    }
                }
                store(rgb.0, 0); store(rgb.1, 1); store(rgb.2, 2); store(outA, 3)
            }
        }

        var info = (keepAlpha ? CGImageAlphaInfo.last : CGImageAlphaInfo.noneSkipLast).rawValue
        if deep { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        guard let provider = CGDataProvider(dataInfo: nil, data: data, size: bytesPerRow * h,
                                            releaseData: { _, data, _ in data.deallocate() })
        else { data.deallocate(); return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8 * bytesPerComponent,
                       bitsPerPixel: 32 * bytesPerComponent, bytesPerRow: bytesPerRow, space: image.colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    static func metadata(from properties: [CFString: Any]) -> [CFString: Any] {
        var out: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyOrientation: 1,
        ]
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary,
                    kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            if let value = properties[key] { out[key] = value }
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            out[kCGImagePropertyExifDictionary] = exif
        }
        var tiff = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        out[kCGImagePropertyTIFFDictionary] = tiff
        return out
    }
}
