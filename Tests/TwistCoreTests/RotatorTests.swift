import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import TwistCore

final class RotatorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A band-limited test scene: smooth gradients plus fine detail, 16-bit sRGB PNG.
    private func makeScene(width: Int, height: Int, name: String, orientation: Int = 1) throws -> URL {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)!
        let px = ctx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = ctx.bytesPerRow / 2
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x), fy = Double(y)
                let r = 0.5 + 0.25 * sin(fx * 0.05) * cos(fy * 0.031) + 0.2 * sin((fx + fy) * 0.9)
                let g = 0.5 + 0.3 * cos(fx * 0.013 + fy * 0.02) + 0.15 * cos(fx * 1.3)
                let b = 0.5 + 0.35 * sin(fy * 0.07) * sin(fx * 0.4)
                let o = y * stride + x * 4
                px[o] = UInt16(max(0, min(1, r)) * 65535)
                px[o + 1] = UInt16(max(0, min(1, g)) * 65535)
                px[o + 2] = UInt16(max(0, min(1, b)) * 65535)
            }
        }
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func pixels(_ url: URL) -> (Int, Int, [Float]) {
        let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let w = img.width, h = img.height
        var data = [Float](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                space: img.colorSpace!, bitmapInfo: info)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (w, h, data)
    }

    func testRoundTripIsNearlyLossless() throws {
        let w = 320, h = 240
        let original = try SourceImage(url: makeScene(width: w, height: h, name: "a.png"))
        let forward = try Rotator.rotate(original, degrees: -10)

        let mid = dir.appendingPathComponent("b.png")
        try Exporter.write(forward, crop: CGRect(x: 0, y: 0, width: forward.width, height: forward.height),
                           source: original, type: .png, to: mid)
        let back = try Rotator.rotate(SourceImage(url: mid), degrees: 10)

        let (_, _, ref) = pixels(original.url)
        let ox = (back.width - w) / 2, oy = (back.height - h) / 2
        var se = 0.0, n = 0
        for y in 20..<(h - 20) {
            for x in 20..<(w - 20) {
                for c in 0..<3 {
                    let d = Double(back.pixels[((y + oy) * back.width + x + ox) * 4 + c] - ref[(y * w + x) * 4 + c])
                    se += d * d
                    n += 1
                }
            }
        }
        let psnr = 10 * log10(1 / (se / Double(n)))
        print("Round-trip PSNR: \(psnr) dB")
        XCTAssertGreaterThan(psnr, 60)
    }

    func testCanvasExpandsToFitAndCornersAreTransparent() throws {
        let source = try SourceImage(url: makeScene(width: 400, height: 300, name: "c.png"))
        let rotated = try Rotator.rotate(source, degrees: -10)
        let t = 10 * Double.pi / 180
        XCTAssertEqual(Double(rotated.width), 400 * cos(t) + 300 * sin(t), accuracy: 2)
        XCTAssertEqual(Double(rotated.height), 400 * sin(t) + 300 * cos(t), accuracy: 2)
        XCTAssertEqual(rotated.pixels[3], 0)
        XCTAssertEqual(rotated.pixels[((rotated.height / 2) * rotated.width + rotated.width / 2) * 4 + 3], 1)
    }

    func testCounterClockwiseDirection() throws {
        // Turning counter-clockwise makes the original top-right corner the topmost point, near the canvas's right side.
        let source = try SourceImage(url: makeScene(width: 400, height: 300, name: "d.png"))
        let r = try Rotator.rotate(source, degrees: 10)
        func alpha(_ x: Int, _ y: Int) -> Float { r.pixels[(y * r.width + x) * 4 + 3] }
        XCTAssertGreaterThan(alpha(r.width - 53, 10), 0.99)
        XCTAssertEqual(alpha(52, 10), 0)
    }

    func testInscribedRectIsFullyCovered() throws {
        let source = try SourceImage(url: makeScene(width: 400, height: 300, name: "e.png"))
        let r = try Rotator.rotate(source, degrees: -10)
        let rect = Rotator.geometry(width: 400, height: 300, degrees: -10).largestInscribedRect
        XCTAssertGreaterThan(rect.width * rect.height, 400 * 300 * 0.6)
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                XCTAssertEqual(r.pixels[(y * r.width + x) * 4 + 3], 1, "uncovered at \(x),\(y)")
            }
        }
    }

    func testExifOrientationIsApplied() throws {
        let source = try SourceImage(url: makeScene(width: 200, height: 100, name: "f.png", orientation: 6))
        XCTAssertEqual(source.width, 100)
        XCTAssertEqual(source.height, 200)
    }

    func testCornersStayTransparentInPNGAndTurnWhiteInJPEG() throws {
        let source = try SourceImage(url: makeScene(width: 200, height: 150, name: "h.png"))
        let rotated = try Rotator.rotate(source, degrees: -10)
        let full = CGRect(x: 0, y: 0, width: rotated.width, height: rotated.height)

        let png = dir.appendingPathComponent("h-out.png")
        try Exporter.write(rotated, crop: full, source: source, type: .png, to: png)
        let (_, _, p) = pixels(png)
        XCTAssertTrue(try SourceImage(url: png).hasAlpha)
        XCTAssertEqual(p[3], 0)

        let jpg = dir.appendingPathComponent("h-out.jpg")
        try Exporter.write(rotated, crop: full, source: source, type: .jpeg, to: jpg)
        let (_, _, j) = pixels(jpg)
        XCTAssertGreaterThan(j[0], 0.97)
        XCTAssertEqual(j[3], 1)
    }

    func testOverwritePreservesTypeAndCrops() throws {
        let url = try makeScene(width: 200, height: 150, name: "g.png")
        let source = try SourceImage(url: url)
        let rotated = try Rotator.rotate(source, degrees: -10)
        try Exporter.overwrite(rotated, crop: CGRect(x: 50, y: 40, width: 80, height: 60), source: source)
        let reloaded = try SourceImage(url: url)
        XCTAssertEqual(reloaded.width, 80)
        XCTAssertEqual(reloaded.height, 60)
        XCTAssertEqual(reloaded.bitsPerComponent, 16)
        XCTAssertFalse(reloaded.hasAlpha)
    }
}
