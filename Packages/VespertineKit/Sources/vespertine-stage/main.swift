//
// Vespertine: renders the album stage (the 3D ways of browsing albums) offline, with the renderer the app uses.
//
//   vespertine-stage --style carousel|cases|records|shelf|crate --png out.png
//       [--covers <folder of pictures>] [--count 60] [--at 12] [--size 1600x1000] [--light] [--calm]
//       [--moving 0.4] (the row caught that far between two albums) [--pointer x,y] [--samples 1|2|4] [--no-reflections]
//       [--playing] (the chosen album is playing) [--time] (also draws 120 frames and prints the GPU's time for one)
//
// Without --covers the albums get covers drawn here (no files needed); every sixth has none, as some albums don't.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Metal
import VespertineVisualizer

struct Options {
    var style = AlbumStageStyle.carousel
    var png = "stage.png"
    var covers: String?
    var count = 60
    var at = 12
    var width = 1600
    var height = 1000
    var light = false
    var calm = false
    var moving = 0.0
    var pointer = SIMD2<Float>(0, 0)
    var samples = 4
    var reflections = true
    var playing = false
    var time = false
}

func parse() -> Options {
    var o = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    func next() -> String { args.isEmpty ? "" : args.removeFirst() }
    while !args.isEmpty {
        switch next() {
        case "--style": o.style = AlbumStageStyle(rawValue: next()) ?? .carousel
        case "--png": o.png = next()
        case "--covers": o.covers = next()
        case "--count": o.count = Int(next()) ?? o.count
        case "--at": o.at = Int(next()) ?? o.at
        case "--size":
            let parts = next().split(separator: "x").compactMap { Int($0) }
            if parts.count == 2 { o.width = parts[0]; o.height = parts[1] }
        case "--light": o.light = true
        case "--calm": o.calm = true
        case "--moving": o.moving = Double(next()) ?? 0
        case "--pointer":
            let parts = next().split(separator: ",").compactMap { Float($0) }
            if parts.count == 2 { o.pointer = SIMD2(parts[0], parts[1]) }
        case "--samples": o.samples = Int(next()) ?? 4
        case "--no-reflections": o.reflections = false
        case "--playing": o.playing = true
        case "--time": o.time = true
        case let other:
            FileHandle.standardError.write("unknown option \(other)\n".data(using: .utf8)!)
        }
    }
    return o
}

func writePNG(_ bytes: [UInt8], width: Int, height: Int, to path: String) {
    var data = bytes
    let provider = CGDataProvider(data: Data(bytes: &data, count: data.count) as CFData)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let rep = NSBitmapImageRep(cgImage: image)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

/// Names for albums that don't exist.
let artists = ["Halden Row", "Mira Okonjo", "The Quiet Engines", "Sable & Finch", "Ostrava Tapes", "Luce Marrow", "Nine Lanterns",
               "Tomas Vale", "Paper Harbour", "Ilse Brandt Trio", "Cold Orchard", "Wren Abernathy"]
let titles = ["Nocturne for a Small Town", "Salt", "Low Winter Sun", "Field Recordings Vol. 2", "Glasshouse", "Second Light",
              "The Long Way Round", "Ferrous", "Animals of the Estuary", "Blue Hour", "Understory", "Meridian", "Soft Machines",
              "Letters Home", "Tidewater"]

/// A cover drawn here: a ground in two colours, a shape or two, and the album's name.
func drawnCover(index: Int, title: String, artist: String) -> CGImage? {
    let side = 1024
    guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    var state = UInt64(index &* 2_654_435_761 &+ 12345)
    func random() -> CGFloat {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat((state >> 33) % 10_000) / 10_000
    }
    func colour(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        NSColor(calibratedHue: h.truncatingRemainder(dividingBy: 1), saturation: s, brightness: b, alpha: a).cgColor
    }
    let hue = random()
    let kind = index % 5
    let dark = random() < 0.55
    let a = colour(hue, 0.25 + 0.6 * random(), dark ? 0.16 + 0.2 * random() : 0.75 + 0.2 * random())
    let b = colour(hue + 0.08 + 0.3 * random(), 0.4 + 0.5 * random(), dark ? 0.45 + 0.4 * random() : 0.35 + 0.3 * random())
    let ink = dark ? CGColor(gray: 0.96, alpha: 1) : CGColor(gray: 0.06, alpha: 1)
    let s = CGFloat(side)
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [a, b] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s * random(), y: 0), options: [.drawsAfterEndLocation])
    switch kind {
    case 0:
        // A sun over a horizon.
        ctx.setFillColor(colour(hue + 0.5, 0.7, 0.95, 0.9))
        ctx.fillEllipse(in: CGRect(x: s * (0.2 + 0.4 * random()), y: s * 0.42, width: s * 0.36, height: s * 0.36))
        ctx.setFillColor(colour(hue, 0.5, 0.1, 0.92))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s * 0.36))
    case 1:
        // Stripes.
        for i in 0..<9 {
            ctx.setFillColor(colour(hue + CGFloat(i) * 0.035, 0.65, 0.35 + CGFloat(i) * 0.07, 0.85))
            ctx.fill(CGRect(x: s * 0.12 + CGFloat(i) * s * 0.085, y: s * 0.30, width: s * 0.05, height: s * 0.58))
        }
    case 2:
        // Rings.
        for i in 0..<7 {
            ctx.setStrokeColor(colour(hue + 0.45, 0.5, 0.9, 0.75))
            ctx.setLineWidth(s * 0.012)
            let r = s * (0.06 + CGFloat(i) * 0.05)
            ctx.strokeEllipse(in: CGRect(x: s * 0.56 - r, y: s * 0.56 - r, width: 2 * r, height: 2 * r))
        }
    case 3:
        // Blocks.
        for _ in 0..<6 {
            ctx.setFillColor(colour(hue + random() * 0.4, 0.6, 0.3 + 0.6 * random(), 0.8))
            ctx.fill(CGRect(x: s * random() * 0.7, y: s * (0.25 + random() * 0.5), width: s * (0.12 + 0.3 * random()),
                            height: s * (0.08 + 0.25 * random())))
        }
    default:
        // A range of hills.
        for layer in 0..<4 {
            ctx.setFillColor(colour(hue + 0.02 * CGFloat(layer), 0.45, 0.55 - 0.12 * CGFloat(layer), 0.95))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: 0))
            var x: CGFloat = 0
            let base = s * (0.62 - 0.13 * CGFloat(layer))
            while x <= s {
                ctx.addLine(to: CGPoint(x: x, y: base + s * 0.08 * sin(x / s * (5 + CGFloat(layer) * 2) + CGFloat(index + layer))))
                x += 16
            }
            ctx.addLine(to: CGPoint(x: s, y: 0))
            ctx.closePath()
            ctx.fillPath()
        }
    }
    func text(_ string: String, size: CGFloat, weight: NSFont.Weight, at point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(cgColor: ink) ?? .white,
            .kern: size * 0.04,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }
    text(artist.uppercased(), size: 40, weight: .semibold, at: CGPoint(x: 64, y: 148))
    text(title, size: 64, weight: .bold, at: CGPoint(x: 62, y: 70))
    return ctx.makeImage()
}

@MainActor
func run() -> Int32 {
    let o = parse()
    guard let renderer = AlbumStageRenderer() else {
        FileHandle.standardError.write("no Metal device, or the shaders did not compile\n".data(using: .utf8)!)
        return 1
    }
    // The pictures: a folder's, or drawn.
    var pictures: [(name: String, image: CGImage)] = []
    if let folder = o.covers {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        for name in names {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if let image = VisualizerArtworkImage.load(contentsOf: url) { pictures.append(((name as NSString).deletingPathExtension, image)) }
        }
    }
    var items: [AlbumStageItem] = []
    var images: [String: CGImage] = [:]
    for i in 0..<max(o.count, 1) {
        let id = "album-\(i)"
        if pictures.isEmpty {
            let artist = artists[(i * 7) % artists.count], title = titles[(i * 11 + i / titles.count) % titles.count]
            items.append(AlbumStageItem(id: id, title: title, artist: artist))
            if i % 6 != 5 { images[id] = drawnCover(index: i, title: title, artist: artist) }
        } else {
            let p = pictures[i % pictures.count]
            let parts = p.name.components(separatedBy: " - ")
            items.append(AlbumStageItem(id: id, title: parts.last ?? p.name, artist: parts.count > 1 ? parts[0] : ""))
            images[id] = p.image
        }
    }
    renderer.style = o.style
    renderer.items = items
    renderer.calm = o.calm
    renderer.backdrop = o.light ? SIMD3(0.965, 0.955, 0.94) : SIMD3(0.051, 0.051, 0.059)
    renderer.pointer = o.pointer
    renderer.fixedQuality = AlbumStageQuality(samples: o.samples, reflections: o.reflections)
    if o.playing, items.indices.contains(o.at) {
        renderer.playing = items[o.at].id
        renderer.isPlaying = true
    }
    renderer.motion.go(to: o.at, animated: false)
    let device = renderer.device
    renderer.coverRequest = { item, side, spine in
        let cover = AlbumStageCover.prepare(image: images[item.id], title: item.title, artist: item.artist, seed: item.seed,
                                            side: side, spine: spine, device: device)
        renderer.setCover(cover, for: item.id)
    }
    // A first frame asks for the covers; they arrive at once here.
    _ = renderer.renderOffscreen(width: o.width, height: o.height, settled: true)
    _ = renderer.renderOffscreen(width: o.width, height: o.height, settled: true)
    if o.moving != 0 {
        renderer.motion.drag(by: o.moving)
        guard let bytes = renderer.renderOffscreen(width: o.width, height: o.height, dt: 0) else { return 1 }
        writePNG(bytes, width: o.width, height: o.height, to: o.png)
    } else {
        guard let bytes = renderer.renderOffscreen(width: o.width, height: o.height, settled: true) else { return 1 }
        writePNG(bytes, width: o.width, height: o.height, to: o.png)
    }
    if o.time {
        let start = Date()
        let frames = 120
        for _ in 0..<frames { _ = renderer.renderOffscreen(width: o.width, height: o.height, settled: true) }
        let ms = Date().timeIntervalSince(start) / Double(frames) * 1000
        print(String(format: "%@ %dx%d %dx: %.2f ms a frame (drawn, read back and waited for)", o.style.rawValue, o.width, o.height,
                     o.samples, ms))
    }
    return 0
}

exit(MainActor.assumeIsolated { run() })
