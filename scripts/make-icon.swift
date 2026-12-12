// Renders Twist's app icon: a photo twisted clockwise inside a crop frame.
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit
import CoreGraphics

let size = 1024.0
let space = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func squircle(_ rect: CGRect, exponent n: Double = 5) -> CGPath {
    let p = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2, cx = rect.midX, cy = rect.midY
    for i in 0...720 {
        let t = Double(i) / 720 * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = squircle(tile)

// Tile with soft shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0, 0, 0.35))
ctx.addPath(tilePath)
ctx.setFillColor(color(0.1, 0.1, 0.12))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let bg = CGGradient(colorsSpace: space, colors: [color(0.16, 0.17, 0.22), color(0.05, 0.05, 0.07)] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// The twisted photo.
let photo = CGRect(x: -250, y: -180, width: 500, height: 360)
ctx.saveGState()
ctx.translateBy(x: 512, y: 512)
ctx.rotate(by: 10 * .pi / 180) // counter-clockwise on screen (y-up context)
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0, 0, 0, 0.55))
ctx.setFillColor(color(1, 1, 1))
ctx.fill(photo.insetBy(dx: -16, dy: -16))
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.clip(to: photo)
let sky = CGGradient(colorsSpace: space, colors: [color(1.0, 0.62, 0.32), color(0.98, 0.33, 0.42), color(0.42, 0.24, 0.62)] as CFArray,
                     locations: [0, 0.5, 1])!
ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: -180), end: CGPoint(x: 0, y: 180), options: [])
ctx.setFillColor(color(1, 0.93, 0.7))
ctx.fillEllipse(in: CGRect(x: 40, y: -40, width: 120, height: 120))
let far = CGMutablePath()
far.move(to: CGPoint(x: -260, y: -190))
far.addLine(to: CGPoint(x: -260, y: -20))
far.addLine(to: CGPoint(x: -120, y: 60))
far.addLine(to: CGPoint(x: 10, y: -30))
far.addLine(to: CGPoint(x: 140, y: 40))
far.addLine(to: CGPoint(x: 260, y: -40))
far.addLine(to: CGPoint(x: 260, y: -190))
ctx.addPath(far)
ctx.setFillColor(color(0.3, 0.17, 0.42))
ctx.fillPath()
let near = CGMutablePath()
near.move(to: CGPoint(x: -260, y: -190))
near.addLine(to: CGPoint(x: -260, y: -90))
near.addLine(to: CGPoint(x: -60, y: -20))
near.addLine(to: CGPoint(x: 120, y: -110))
near.addLine(to: CGPoint(x: 260, y: -70))
near.addLine(to: CGPoint(x: 260, y: -190))
ctx.addPath(near)
ctx.setFillColor(color(0.16, 0.1, 0.25))
ctx.fillPath()
ctx.restoreGState()

// The straight crop frame.
let frame = CGRect(x: 282, y: 352, width: 460, height: 320)
ctx.setStrokeColor(color(1, 1, 1, 0.9))
ctx.setLineWidth(4)
ctx.stroke(frame)
ctx.setFillColor(color(1, 1, 1))
ctx.setShadow(offset: .zero, blur: 6, color: color(0, 0, 0, 0.4))
let t = 16.0, len = 70.0
for (x, sx) in [(frame.minX - t, 1.0), (frame.maxX + t, -1.0)] {
    for (y, sy) in [(frame.minY - t, 1.0), (frame.maxY + t, -1.0)] {
        ctx.fill(CGRect(x: x, y: y, width: len * sx, height: t).standardized)
        ctx.fill(CGRect(x: x, y: y, width: t, height: len * sy).standardized)
    }
}
ctx.restoreGState()

// Subtle rim light.
ctx.addPath(tilePath)
ctx.setStrokeColor(color(1, 1, 1, 0.12))
ctx.setLineWidth(3)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
