import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum TwistError: LocalizedError {
    case unreadable(URL)
    case unwritable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url): return "“\(url.lastPathComponent)” isn’t an image Twist can open."
        case .unwritable(let reason): return reason
        }
    }
}

/// An image file as it sits on disk: raw pixels plus everything needed to write it back faithfully.
public final class SourceImage: @unchecked Sendable {
    public let url: URL
    public let type: UTType
    public let image: CGImage
    /// EXIF orientation (1–8). Applied losslessly before rotation.
    public let orientation: Int
    public let properties: [CFString: Any]
    public let colorSpace: CGColorSpace
    public let bitsPerComponent: Int
    public let hasAlpha: Bool

    public var rawWidth: Int { image.width }
    public var rawHeight: Int { image.height }
    public var width: Int { orientation >= 5 ? image.height : image.width }
    public var height: Int { orientation >= 5 ? image.width : image.height }

    public init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let typeID = CGImageSourceGetType(source) as String?,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw TwistError.unreadable(url) }

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        self.url = url
        self.type = UTType(typeID) ?? .png
        self.image = image
        self.properties = props
        self.orientation = min(max((props[kCGImagePropertyOrientation] as? Int) ?? 1, 1), 8)
        self.bitsPerComponent = image.bitsPerComponent
        if let space = image.colorSpace, space.model == .rgb {
            self.colorSpace = space
        } else {
            self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
    }

    /// A small, correctly oriented rendition for instant on-screen feedback.
    public func makeThumbnail(maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Maps a pixel in the upright (oriented) image to its location in the stored raw pixels.
    @inline(__always)
    func rawCoordinate(x: Int, y: Int) -> (Int, Int) {
        let rw = rawWidth, rh = rawHeight
        switch orientation {
        case 2: return (rw - 1 - x, y)
        case 3: return (rw - 1 - x, rh - 1 - y)
        case 4: return (x, rh - 1 - y)
        case 5: return (y, x)
        case 6: return (y, rh - 1 - x)
        case 7: return (rw - 1 - y, rh - 1 - x)
        case 8: return (rw - 1 - y, x)
        default: return (x, y)
        }
    }
}
