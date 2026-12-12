import Accelerate
import CoreGraphics
import Foundation

/// The rotated, expanded canvas: premultiplied RGBA floats, interleaved, in the source colour space.
public final class RotatedImage: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let pixels: UnsafeMutablePointer<Float>
    public let colorSpace: CGColorSpace

    init(width: Int, height: Int, colorSpace: CGColorSpace) {
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        pixels = .allocate(capacity: width * height * 4)
    }

    deinit { pixels.deallocate() }

    /// A display-sized 8-bit rendition of the canvas.
    public func makePreview(maxPixelSize: Int) -> CGImage? {
        let scale = min(1, Double(maxPixelSize) / Double(max(width, height)))
        let pw = max(1, Int((Double(width) * scale).rounded()))
        let ph = max(1, Int((Double(height) * scale).rounded()))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: width * height * 16, releaseData: { _, _, _ in }),
              let full = CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128,
                                 bytesPerRow: width * 16, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info),
                                 provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        return withExtendedLifetime(self) { ctx.makeImage() }
    }
}

/// High-fidelity arbitrary-angle rotation.
///
/// Uses the three-shear factorisation R = Sx(−tan θ/2) · Sy(sin θ) · Sx(−tan θ/2) (Paeth 1986), with every 1-D
/// shear performed as an exact integer shift plus a sub-pixel shift by band-limited (sinc) interpolation via the
/// FFT shift theorem (Unser, Thévenaz & Yaroslavsky 1995; Larkin, Oldfield & Klemm 1997). Each shear has unit
/// determinant and the sinc translation is lossless for sampled data, so the rotation preserves all spatial
/// frequencies and is reversible up to floating-point round-off. Lines are extended by edge replication and a
/// smooth cosine taper before the FFT, so image borders don't cause ringing. Coverage of the expanded corners is
/// computed analytically for perfectly anti-aliased edges.
public enum Rotator {
    public struct Geometry: Sendable {
        public let sourceWidth: Int
        public let sourceHeight: Int
        public let canvasWidth: Int
        public let canvasHeight: Int
        public let radians: Double
        let workWidth: Int
        let workHeight: Int

        /// Largest axis-aligned rectangle fully covered by the rotated image, in canvas pixels (y down).
        public var largestInscribedRect: CGRect {
            let w = Double(sourceWidth), h = Double(sourceHeight)
            let sinA = abs(sin(radians)), cosA = abs(cos(radians))
            let longIsWidth = w >= h
            let long = longIsWidth ? w : h, short = longIsWidth ? h : w
            var wr: Double, hr: Double
            if short <= 2 * sinA * cosA * long || abs(sinA - cosA) < 1e-10 {
                let x = 0.5 * short
                (wr, hr) = longIsWidth ? (x / sinA, x / cosA) : (x / cosA, x / sinA)
            } else {
                let cos2A = cosA * cosA - sinA * sinA
                wr = (w * cosA - h * sinA) / cos2A
                hr = (h * cosA - w * sinA) / cos2A
            }
            // Inset by a pixel so no anti-aliased edge pixel is included.
            let iw = max(1, Int(wr.rounded(.down)) - 2), ih = max(1, Int(hr.rounded(.down)) - 2)
            return CGRect(x: (canvasWidth - iw) / 2, y: (canvasHeight - ih) / 2, width: iw, height: ih)
        }
    }

    /// Standard sign convention: negative degrees rotate clockwise as seen on screen.
    /// `Geometry.radians` holds the resulting clockwise angle.
    public static func geometry(width: Int, height: Int, degrees: Double) -> Geometry {
        let theta = -degrees * .pi / 180
        let a = -tan(theta / 2), b = sin(theta)
        let hw = Double(width) / 2, hh = Double(height) / 2
        var maxX = hw, maxY = hh, finalX = 0.0, finalY = 0.0
        for (x0, y0) in [(-hw, -hh), (hw, -hh), (-hw, hh), (hw, hh)] {
            let x1 = x0 + a * y0
            let y2 = y0 + b * x1
            let x3 = x1 + a * y2
            maxX = max(maxX, abs(x1), abs(x3))
            maxY = max(maxY, abs(y2))
            finalX = max(finalX, abs(x3))
            finalY = max(finalY, abs(y2))
        }
        // Keep parity with the source so the source pixel grid sits on whole-pixel offsets.
        func fit(_ extent: Double, _ parity: Int) -> Int {
            var n = Int((2 * extent - 1e-6).rounded(.up))
            if (n - parity) % 2 != 0 { n += 1 }
            return n
        }
        return Geometry(
            sourceWidth: width, sourceHeight: height,
            canvasWidth: fit(finalX, width), canvasHeight: fit(finalY, height),
            radians: theta,
            workWidth: fit(maxX, width) + 4, workHeight: fit(maxY, height) + 4
        )
    }

    /// Negative degrees rotate clockwise as seen on screen.
    public static func rotate(_ source: SourceImage, degrees: Double) throws -> RotatedImage {
        let g = geometry(width: source.width, height: source.height, degrees: degrees)
        let work = try loadWorkPlanes(source, geometry: g)
        defer { work.forEach { $0.deallocate() } }

        let a = -tan(g.radians / 2), b = sin(g.radians)
        let ww = g.workWidth, wh = g.workHeight
        let channelPairs: [(Int, Int?)] = source.hasAlpha ? [(0, 1), (2, 3)] : [(0, 1), (2, nil)]

        shear(work, pairs: channelPairs, lineCount: wh, length: ww, lineStride: ww, elementStride: 1) { y in
            a * (Double(y) + 0.5 - Double(wh) / 2)
        }
        shear(work, pairs: channelPairs, lineCount: ww, length: wh, lineStride: 1, elementStride: ww) { x in
            b * (Double(x) + 0.5 - Double(ww) / 2)
        }
        shear(work, pairs: channelPairs, lineCount: wh, length: ww, lineStride: ww, elementStride: 1) { y in
            a * (Double(y) + 0.5 - Double(wh) / 2)
        }

        return compose(work, geometry: g, hasAlpha: source.hasAlpha, colorSpace: source.colorSpace)
    }

    // MARK: - Decoding into planar, edge-extended work buffers

    private static func loadWorkPlanes(_ source: SourceImage, geometry g: Geometry) throws -> [UnsafeMutablePointer<Float>] {
        let rw = source.rawWidth, rh = source.rawHeight
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let raw = UnsafeMutablePointer<Float>.allocate(capacity: rw * rh * 4)
        defer { raw.deallocate() }
        guard let ctx = CGContext(data: raw, width: rw, height: rh, bitsPerComponent: 32, bytesPerRow: rw * 16,
                                  space: source.colorSpace, bitmapInfo: info)
        else { throw TwistError.unreadable(source.url) }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(source.image, in: CGRect(x: 0, y: 0, width: rw, height: rh))

        let ww = g.workWidth, wh = g.workHeight
        let w = source.width, h = source.height
        let offX = (ww - w) / 2, offY = (wh - h) / 2
        let channels = source.hasAlpha ? 4 : 3
        let planes = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: ww * wh) }

        DispatchQueue.concurrentPerform(iterations: wh) { wy in
            let oy = min(max(wy - offY, 0), h - 1)
            let row = wy * ww
            for wx in 0..<ww {
                let ox = min(max(wx - offX, 0), w - 1)
                let (rx, ry) = source.rawCoordinate(x: ox, y: oy)
                let src = (ry * rw + rx) * 4
                for c in 0..<channels { planes[c][row + wx] = raw[src + c] }
            }
        }
        return planes
    }

    // MARK: - 1-D shears

    private final class ShiftKernel: @unchecked Sendable {
        let n: Int
        let forward: vDSP_DFT_Setup
        let inverse: vDSP_DFT_Setup
        let omega: [Float]

        init(minimumLength: Int) {
            let n = Rotator.dftLength(atLeast: minimumLength)
            self.n = n
            forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
            inverse = vDSP_DFT_zop_CreateSetup(forward, vDSP_Length(n), .INVERSE)!
            omega = (0..<n).map { k in
                let signed = k <= n / 2 ? k : k - n
                return Float(2 * Double.pi * Double(signed) / Double(n))
            }
        }

        deinit {
            vDSP_DFT_DestroySetup(inverse)
            vDSP_DFT_DestroySetup(forward)
        }
    }

    private final class Scratch {
        let reIn, imIn, reOut, imOut, phase, cosv, sinv: UnsafeMutablePointer<Float>
        init(_ n: Int) {
            reIn = .allocate(capacity: n); imIn = .allocate(capacity: n)
            reOut = .allocate(capacity: n); imOut = .allocate(capacity: n)
            phase = .allocate(capacity: n); cosv = .allocate(capacity: n); sinv = .allocate(capacity: n)
        }
        deinit { [reIn, imIn, reOut, imOut, phase, cosv, sinv].forEach { $0.deallocate() } }
    }

    private static func shear(
        _ planes: [UnsafeMutablePointer<Float>], pairs: [(Int, Int?)],
        lineCount: Int, length: Int, lineStride: Int, elementStride: Int,
        shift: (Int) -> Double
    ) {
        let kernel = ShiftKernel(minimumLength: length + 32)
        let chunks = min(lineCount, ProcessInfo.processInfo.activeProcessorCount * 4)
        DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
            let scratch = Scratch(kernel.n)
            let start = chunk * lineCount / chunks, end = (chunk + 1) * lineCount / chunks
            for line in start..<end {
                let d = shift(line)
                for (c0, c1) in pairs {
                    shiftLine(planes[c0] + line * lineStride, c1.map { planes[$0] + line * lineStride },
                              length: length, stride: elementStride, by: d, kernel: kernel, scratch: scratch)
                }
            }
        }
    }

    /// Shifts one (or two, packed as real and imaginary parts) lines by `d` pixels: out[i] = in[i − d].
    private static func shiftLine(
        _ p0: UnsafeMutablePointer<Float>, _ p1: UnsafeMutablePointer<Float>?,
        length: Int, stride: Int, by d: Double, kernel: ShiftKernel, scratch s: Scratch
    ) {
        let n = kernel.n
        let whole = Int(d.rounded())
        let fraction = Float(d - Double(whole))

        for i in 0..<length {
            let src = min(max(i - whole, 0), length - 1) * stride
            s.reIn[i] = p0[src]
            s.imIn[i] = p1?[src] ?? 0
        }
        if abs(fraction) > 1e-7 {
            // Smoothly bridge the last sample back to the first so the periodic FFT sees no discontinuity.
            let lastRe = s.reIn[length - 1], firstRe = s.reIn[0]
            let lastIm = s.imIn[length - 1], firstIm = s.imIn[0]
            let span = Float(n - length + 1)
            for i in length..<n {
                let t = 0.5 - 0.5 * cos(Float.pi * Float(i - length + 1) / span)
                s.reIn[i] = lastRe + (firstRe - lastRe) * t
                s.imIn[i] = lastIm + (firstIm - lastIm) * t
            }

            vDSP_DFT_Execute(kernel.forward, s.reIn, s.imIn, s.reOut, s.imOut)
            var f = -fraction
            vDSP_vsmul(kernel.omega, 1, &f, s.phase, 1, vDSP_Length(n))
            var count = Int32(n)
            vvsincosf(s.sinv, s.cosv, s.phase, &count)
            // Nyquist bin: keep the operator real so packed channels don't bleed into each other.
            s.cosv[n / 2] = cos(Float.pi * fraction)
            s.sinv[n / 2] = 0
            var spectrum = DSPSplitComplex(realp: s.reOut, imagp: s.imOut)
            var factor = DSPSplitComplex(realp: s.cosv, imagp: s.sinv)
            vDSP_zvmul(&spectrum, 1, &factor, 1, &spectrum, 1, vDSP_Length(n), 1)
            vDSP_DFT_Execute(kernel.inverse, s.reOut, s.imOut, s.reIn, s.imIn)
            var scale = 1 / Float(n)
            vDSP_vsmul(s.reIn, 1, &scale, s.reIn, 1, vDSP_Length(length))
            vDSP_vsmul(s.imIn, 1, &scale, s.imIn, 1, vDSP_Length(length))
        }

        for i in 0..<length {
            p0[i * stride] = s.reIn[i]
            p1?[i * stride] = s.imIn[i]
        }
    }

    static func dftLength(atLeast minimum: Int) -> Int {
        var best = Int.max
        for f in [1, 3, 5, 15] {
            var n = f * 16
            while n < minimum { n *= 2 }
            best = min(best, n)
        }
        return best
    }

    // MARK: - Final canvas with analytic coverage

    private static func compose(_ planes: [UnsafeMutablePointer<Float>], geometry g: Geometry,
                                hasAlpha: Bool, colorSpace: CGColorSpace) -> RotatedImage {
        let out = RotatedImage(width: g.canvasWidth, height: g.canvasHeight, colorSpace: colorSpace)
        let cw = g.canvasWidth, ch = g.canvasHeight, ww = g.workWidth
        let offX = (g.workWidth - cw) / 2, offY = (g.workHeight - ch) / 2
        let c = cos(g.radians), s = sin(g.radians)
        let hw = Double(g.sourceWidth) / 2, hh = Double(g.sourceHeight) / 2
        let px = out.pixels

        DispatchQueue.concurrentPerform(iterations: ch) { j in
            let y = Double(j) + 0.5 - Double(ch) / 2
            let workRow = (j + offY) * ww + offX
            for i in 0..<cw {
                let x = Double(i) + 0.5 - Double(cw) / 2
                let u = c * x + s * y, v = -s * x + c * y
                let coverage = Float(min(max(min(hw - abs(u), hh - abs(v)) + 0.5, 0), 1))
                let w = workRow + i
                let alpha = hasAlpha ? min(max(planes[3][w], 0), 1) : 1
                let o = (j * cw + i) * 4
                px[o] = min(max(planes[0][w], 0), alpha) * coverage
                px[o + 1] = min(max(planes[1][w], 0), alpha) * coverage
                px[o + 2] = min(max(planes[2][w], 0), alpha) * coverage
                px[o + 3] = alpha * coverage
            }
        }
        return out
    }
}
