// Draws the Vespertine app icon (obsidian field, brass crescent, waveform) at every macOS size.
// The icon is pre-masked per Apple's Big Sur+ template: a transparent 1024 canvas with the 824 x 824 continuous-corner
// squircle centred and a soft drop shadow. macOS 14.4-15.x never masks app icons (only 26+ does), so a full-bleed
// square would show there as a plain square.
// Usage: swift scripts/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])

/// Continuous-corner ("squircle") rounded rect with 60% corner smoothing, the iOS/macOS look (Figma's construction).
func squircle(_ rect: CGRect, radius r: CGFloat, smoothing: CGFloat = 0.6) -> CGPath {
    let deg = CGFloat.pi / 180
    let p = (1 + smoothing) * r
    let arcMeasure = 90 * (1 - smoothing)
    let arcLen = sin(arcMeasure / 2 * deg) * r * 2.0.squareRoot()
    let c = r * tan((90 - arcMeasure) / 4 * deg) * cos(45 * smoothing * deg)
    let d = c * tan(45 * smoothing * deg)
    let b = (p - arcLen - c - d) / 3
    let a = 2 * b
    let beta = 45 * smoothing * deg
    let k = 4.0 / 3.0 * tan(arcMeasure * deg / 4) * r
    // Top-right corner, y-down, vertex at the origin; the edge arrives along +x and leaves along +y.
    let e1 = CGPoint(x: -p + a + b + c, y: d)
    let e2 = CGPoint(x: e1.x + arcLen, y: e1.y + arcLen)
    let segs: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: -p + a, y: 0), CGPoint(x: -p + a + b, y: 0), e1),
        (CGPoint(x: e1.x + k * cos(beta), y: e1.y + k * sin(beta)),
         CGPoint(x: e2.x - k * sin(beta), y: e2.y - k * cos(beta)), e2),
        (CGPoint(x: e2.x + d, y: e2.y + c), CGPoint(x: e2.x + d, y: e2.y + b + c), CGPoint(x: 0, y: p)),
    ]
    let w = rect.width, h = rect.height
    let path = CGMutablePath()
    for q in 0..<4 {
        // Quarter turns about the centre take top-right to bottom-right, bottom-left, top-left.
        func map(_ pt: CGPoint) -> CGPoint {
            var x = pt.x + w / 2, y = pt.y - h / 2   // top-right vertex sits at (w/2, -h/2) from the centre
            for _ in 0..<q { (x, y) = (-y, x) }
            return CGPoint(x: rect.midX + x, y: rect.midY - y)
        }
        if q == 0 { path.move(to: map(CGPoint(x: -p, y: 0))) } else { path.addLine(to: map(CGPoint(x: -p, y: 0))) }
        for s in segs { path.addCurve(to: map(s.2), control1: map(s.0), control2: map(s.1)) }
    }
    path.closeSubpath()
    return path
}

func draw(_ px: Int) -> Data {
    let full = CGFloat(px)
    let s = full * 824 / 1024   // artwork edge: the Big Sur template's 824 pt squircle inside the 1024 canvas
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func c(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
    }
    let inset = (full - s) / 2
    let shape = squircle(CGRect(x: inset, y: inset, width: s, height: s), radius: s * 0.2250)
    // Soft drop shadow under the squircle (template: 10 px down, 20 px blur at 1024), then clip the artwork to it.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -full * 10 / 1024), blur: full * 20 / 1024,
                  color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5))
    ctx.addPath(shape)
    ctx.setFillColor(c(0x0B0B0D))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.translateBy(x: inset, y: inset)
    let bg = CGGradient(colorsSpace: nil, colors: [c(0x1C1C21), c(0x0B0B0D)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    // Ambient glow.
    let glow = CGGradient(colorsSpace: nil, colors: [c(0xC8A66A, 0.22), c(0xC8A66A, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.5, y: s * 0.56), startRadius: 0,
                           endCenter: CGPoint(x: s * 0.5, y: s * 0.56), endRadius: s * 0.48, options: [])
    // Crescent: brass disc with an offset "bite" filled by the field colour.
    let r = s * 0.25
    let center = CGPoint(x: s * 0.5, y: s * 0.57)
    let disc = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    let brass = CGGradient(colorsSpace: nil, colors: [c(0xF0DAAA), c(0xC8A66A), c(0x7C6541)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(brass, start: CGPoint(x: disc.minX, y: disc.maxY), end: CGPoint(x: disc.maxX, y: disc.minY), options: [])
    let br = r * 0.86
    let bite = CGRect(x: center.x + r * 0.42 - br, y: center.y + r * 0.22 - br, width: 2 * br, height: 2 * br)
    ctx.addEllipse(in: bite)
    ctx.clip()
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.5, y: s * 0.56), startRadius: 0,
                           endCenter: CGPoint(x: s * 0.5, y: s * 0.56), endRadius: s * 0.48, options: [])
    ctx.restoreGState()
    // Waveform baseline.
    ctx.setStrokeColor(c(0xE7CD98, 0.9))
    ctx.setLineCap(.round)
    let heights: [CGFloat] = [0.02, 0.05, 0.09, 0.06, 0.12, 0.08, 0.04, 0.10, 0.06, 0.03, 0.05, 0.02]
    let w = s * 0.024
    ctx.setLineWidth(w)
    let startX = s * 0.5 - CGFloat(heights.count - 1) * w * 1.1
    for (i, h) in heights.enumerated() {
        let x = startX + CGFloat(i) * w * 2.2
        ctx.move(to: CGPoint(x: x, y: s * 0.22 - h * s * 0.5))
        ctx.addLine(to: CGPoint(x: x, y: s * 0.22 + h * s * 0.5))
    }
    ctx.strokePath()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try! draw(pt * scale).write(to: out.appendingPathComponent(name))
        images.append(#"{ "idiom": "mac", "size": "\#(pt)x\#(pt)", "scale": "\#(scale)x", "filename": "\#(name)" }"#)
    }
}
try! #"{ "images": [ \#(images.joined(separator: ",\n")) ], "info": { "author": "xcode", "version": 1 } }"#
    .write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("icon written")
