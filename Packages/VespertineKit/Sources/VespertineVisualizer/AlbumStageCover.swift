//
// Vespertine: what the album stage needs of one album's cover, made ready off the main thread: its picture as a
// texture, its two colours, and the spine of its CD case (the artist and the title set on the cover's colour, as a
// tray card's edge is).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import CoreText
import Metal
import MetalKit

public struct AlbumStageCover: @unchecked Sendable {
    let art: MTLTexture?
    let spine: MTLTexture?
    /// The cover's main colour and a second one that stands apart from it (sRGB).
    public let colour: SIMD3<Float>
    public let accent: SIMD3<Float>
    /// The side the picture was asked for at, in pixels.
    public let side: Int

    public var hasPicture: Bool { art != nil }

    /// Makes an album's cover ready for the stage: call it off the main thread. `image`: its picture, if it has one
    /// (drawn square, filling, at no more than `side` pixels). `seed`: the album's own number, for the colours of an
    /// album with no picture.
    public static func prepare(image: CGImage?, title: String, artist: String, seed: Float, side: Int, spine wantsSpine: Bool,
                               device: MTLDevice) -> AlbumStageCover {
        prepared(image: image, title: title, artist: artist, seed: seed, side: side, spine: wantsSpine, device: device).cover
    }

    /// `prepare`, with the ways the picture's texture came other than the plain one. `loader`: stands in for the system's
    /// texture loader (tests).
    static func prepared(image: CGImage?, title: String, artist: String, seed: Float, side: Int, spine wantsSpine: Bool,
                         device: MTLDevice, loader: TextureLoading? = nil) -> (cover: AlbumStageCover, fallbacks: [AlbumStageCoverFallback]) {
        var fallbacks: [AlbumStageCoverFallback] = []
        let square = image.flatMap { Self.square($0, side: max(side, 16)) }
        let colours = square.flatMap(Self.colours(of:)) ?? Self.colours(seed: seed)
        var art: MTLTexture?
        if let square {
            let made = texture(from: square, device: device, loader: loader)
            art = made.texture
            fallbacks += made.fallback.map { [$0] } ?? []
            if art == nil { fallbacks.append(.noTexture) }
        }
        let spine = wantsSpine
            ? Self.spine(title: title, artist: artist, colour: colours.colour, accent: colours.accent)
                .flatMap { texture(from: $0, device: device, loader: loader).texture }
            : nil
        return (AlbumStageCover(art: art, spine: spine, colour: colours.colour, accent: colours.accent, side: side), fallbacks)
    }

    // MARK: Textures

    /// Makes a texture of a picture with the given options (the system's texture loader, or a stand-in for it in tests).
    public typealias TextureLoading = (CGImage, [MTKTextureLoader.Option: Any]) throws -> MTLTexture

    /// The texture loader didn't answer in time (`SystemTextureLoader`); stand-ins in tests throw it too.
    typealias LoaderStalled = SystemTextureLoader.Stalled

    /// `image` (8-bit sRGB, as `square` and `spine` make it) as a mipmapped texture of its raw values. The system's texture
    /// loader is asked first with every option, then with fewer (some GPUs and systems refuse private storage or the
    /// loader's mipmaps), then with none; if it refuses every way, or doesn't answer, the picture is uploaded by hand. So a
    /// cover that was decoded is never left without its texture. `loader`: the system's (`SystemTextureLoader.shared`)
    /// unless given.
    static func texture(from image: CGImage, device: MTLDevice, loader: TextureLoading? = nil)
        -> (texture: MTLTexture?, fallback: AlbumStageCoverFallback?) {
        let load = loader ?? SystemTextureLoader.shared.loading(device: device)
        let attempts: [[MTKTextureLoader.Option: Any]] = [
            [.SRGB: false, .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue,
             .textureStorageMode: MTLStorageMode.private.rawValue],
            // Only what keeps the picture's values.
            [.SRGB: false, .textureUsage: MTLTextureUsage.shaderRead.rawValue],
            // Nothing at all: a texture that would then read as sRGB is looked at as plain values, as the shaders expect.
            [:],
        ]
        var stalled = false
        for (index, options) in attempts.enumerated() {
            do {
                let made = try load(image, options)
                if let plain = rawValues(made) { return (plain, index == 0 ? nil : .plainLoader) }
            } catch is LoaderStalled {
                stalled = true
                break   // asking again would only wait again
            } catch {
                continue
            }
        }
        // By hand: with mipmaps, and failing that without.
        if let made = uploaded(image, device: device) ?? uploaded(image, device: device, mipmapped: false) {
            return (made, stalled ? .loaderStalled : .uploadedByHand)
        }
        return (nil, nil)
    }

    /// `texture` looked at as its stored values: an sRGB format's plain twin (the same bytes, not converted to linear).
    static func rawValues(_ texture: MTLTexture) -> MTLTexture? {
        let plain: MTLPixelFormat? = switch texture.pixelFormat {
        case .rgba8Unorm_srgb: .rgba8Unorm
        case .bgra8Unorm_srgb: .bgra8Unorm
        default: nil
        }
        guard let plain else { return texture }
        return texture.makeTextureView(pixelFormat: plain)
    }

    /// The picture's bytes copied into a texture, with its mipmaps drawn here, each half the one before (call it off the
    /// main thread). Nothing waits on the GPU, so this works whatever else is busy.
    static func uploaded(_ image: CGImage, device: MTLDevice, mipmapped: Bool = true) -> MTLTexture? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: mipmapped)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        var level: CGImage? = image
        for mip in 0..<texture.mipmapLevelCount {
            let lw = max(1, w >> mip), lh = max(1, h >> mip)
            var bytes = [UInt8](repeating: 0, count: lw * lh * 4)
            let drawn = bytes.withUnsafeMutableBytes { raw -> CGImage? in
                guard let source = level,
                      let ctx = CGContext(data: raw.baseAddress, width: lw, height: lh, bitsPerComponent: 8, bytesPerRow: lw * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                ctx.interpolationQuality = .medium
                ctx.draw(source, in: CGRect(x: 0, y: 0, width: lw, height: lh))
                return ctx.makeImage()
            }
            guard let drawn else { return mip == 0 ? nil : texture }
            texture.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: mip, withBytes: bytes, bytesPerRow: lw * 4)
            level = drawn
        }
        return texture
    }

    // MARK: The picture

    /// `image` filling a square of at most `side` pixels (cropped about its middle, never enlarged), as 8-bit sRGB.
    static func square(_ image: CGImage, side: Int) -> CGImage? {
        let shortest = min(image.width, image.height)
        guard shortest > 0 else { return nil }
        let out = min(side, shortest)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: out, height: out, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: out, height: out))
        let scale = Double(out) / Double(shortest)
        let w = Double(image.width) * scale, h = Double(image.height) * scale
        ctx.draw(image, in: CGRect(x: (Double(out) - w) / 2, y: (Double(out) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: Its colours

    /// A cover's main colour (what it is on the whole) and the part of it that stands furthest from that.
    static func colours(of image: CGImage) -> (colour: SIMD3<Float>, accent: SIMD3<Float>)? {
        let n = 8
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixels, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        let cells: [SIMD3<Float>] = (0..<(n * n)).map { (i: Int) -> SIMD3<Float> in
            let base = i * 4
            let rgb = SIMD3<Float>(Float(pixels[base]), Float(pixels[base + 1]), Float(pixels[base + 2]))
            return rgb / 255
        }
        return colours(ofCells: cells)
    }

    static func colours(ofCells cells: [SIMD3<Float>]) -> (colour: SIMD3<Float>, accent: SIMD3<Float>) {
        guard !cells.isEmpty else { return colours(seed: 0.5) }
        let mean = cells.reduce(SIMD3<Float>.zero, +) / Float(cells.count)
        // The cell furthest from the whole, with a little favour to the vivid.
        func vivid(_ c: SIMD3<Float>) -> Float { c.max() - c.min() }
        let accent = cells.max { a, b in
            simd_length(a - mean) + 0.5 * vivid(a) < simd_length(b - mean) + 0.5 * vivid(b)
        } ?? mean
        return (mean, accent)
    }

    /// The colours of an album with no picture: a quiet pair of its own.
    static func colours(seed: Float) -> (colour: SIMD3<Float>, accent: SIMD3<Float>) {
        let hue = seed.truncatingRemainder(dividingBy: 1)
        func rgb(_ h: Float, _ s: Float, _ v: Float) -> SIMD3<Float> {
            let k = SIMD3<Float>(5, 3, 1).map { ($0 + h * 6).truncatingRemainder(dividingBy: 6) }
            let f = k.map { v - v * s * max(0, min($0, 4 - $0, 1)) }
            return SIMD3(f[0], f[1], f[2])
        }
        return (rgb(hue, 0.34, 0.46), rgb((hue + 0.08).truncatingRemainder(dividingBy: 1), 0.42, 0.24))
    }

    // MARK: Its spine

    /// The spine's picture: this wide and tall in pixels (a jewel case's spine is 10.4 × 125 mm, the card in it a
    /// little less).
    static let spineSize = (width: 80, height: 960)

    /// The words of a spine and their colours: the card is the cover's main colour (kept dark or light enough to be
    /// a ground), the words the black or white that reads on it.
    static func spineColours(colour: SIMD3<Float>, accent: SIMD3<Float>) -> (ground: SIMD3<Float>, ink: SIMD3<Float>, mark: SIMD3<Float>) {
        func luminance(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        let light = luminance(colour)
        // Mid greys read badly either way: push them off the middle, keeping their hue.
        var ground = colour
        if light > 0.38 && light < 0.62 { ground = light < 0.5 ? colour * 0.72 : colour + (SIMD3<Float>(repeating: 1) - colour) * 0.3 }
        let ink: SIMD3<Float> = luminance(ground) > 0.5 ? SIMD3(repeating: 0.08) : SIMD3(repeating: 0.95)
        // The mark at the foot of the spine: the cover's other colour, if it shows on the ground.
        let mark = abs(luminance(accent) - luminance(ground)) > 0.18 || simd_length(accent - ground) > 0.35 ? accent : ink
        return (ground, ink, mark)
    }

    static func spine(title: String, artist: String, colour: SIMD3<Float>, accent: SIMD3<Float>) -> CGImage? {
        let w = spineSize.width, h = spineSize.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let c = spineColours(colour: colour, accent: accent)
        func cg(_ v: SIMD3<Float>, _ a: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: a)
        }
        ctx.setFillColor(cg(c.ground))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // The mark at the foot.
        ctx.setFillColor(cg(c.mark))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: 26))

        // The words run down the spine, their tops to the right: the artist, then the title, as on most spines.
        let size = CGFloat(w) * 0.43
        let bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let plain = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let room = CGFloat(h) - 26 - 60
        func line(_ text: String, _ font: CTFont, _ alpha: CGFloat, width: CGFloat) -> CTLine {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(c.ink, alpha),
            ]
            let whole = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
            return CTLineCreateTruncatedLine(whole, Double(width), .end, dots) ?? whole
        }
        func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }
        let gap = size * 0.9
        let first = artist.isEmpty ? nil : line(artist, bold, 1, width: title.isEmpty ? room : room * 0.46)
        let used = first.map { width($0) + gap } ?? 0
        let second = title.isEmpty ? nil : line(title, plain, 0.86, width: max(room - used, room * 0.3))
        ctx.saveGState()
        // The baseline runs from the top of the picture down it.
        ctx.translateBy(x: CGFloat(w) / 2 - size * 0.36, y: CGFloat(h) - 34)
        ctx.rotate(by: -.pi / 2)
        var x: CGFloat = 0
        for l in [first, second].compactMap({ $0 }) {
            ctx.textPosition = CGPoint(x: x, y: 0)
            CTLineDraw(l, ctx)
            x += width(l) + gap
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }
}

private extension SIMD3 where Scalar == Float {
    func map(_ f: (Float) -> Float) -> [Float] { [f(x), f(y), f(z)] }
}
