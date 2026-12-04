//
// Vespertine: the album stage's covers come in whatever the picture's file and the Mac: every format the 2D grid shows,
// another file or edition when one won't decode, AppKit when ImageIO can't, and a texture when the loader refuses.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalKit
import Testing
import UniformTypeIdentifiers
@testable import VespertineVisualizer

// One at a time: several tests at once would stand in each other's way at the texture loader. Whatever waits for the
// system's texture loader is worked out off Swift's shared threads (`SharedThreads.off`): the loader needs one of those
// free, and on a three-core runner a test waiting for it on one of them could take the last.
@Suite("Album stage covers, any file, any Mac", .serialized)
struct AlbumStageCoverLoadingTests {
    /// The system's texture loader, given all the time it could want: for the tests of which file or edition a cover
    /// comes from, where it answering a little late on a busy runner is no failure (the stage's own gives up after 2 s and
    /// uploads by hand, which `loaderStalls`, `loaderMissedItsTime` and `everySharedThreadTaken` look at).
    static let patient = SystemTextureLoader(timeout: .seconds(120))

    // MARK: Fixtures

    /// The orange every RGB fixture is filled with.
    static let orange = SIMD3<Float>(0.8, 0.2, 0.1)

    /// A solid picture in `space` (nil: sRGB) of `bits` per component, encoded as `type`.
    static func encode(width: Int, height: Int, space: CGColorSpace? = nil, bits: Int = 8, type: UTType = .jpeg,
                       properties: [CFString: Any] = [:]) throws -> Data {
        let space = space ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let components = space.numberOfComponents
        var info = (components == 3 ? CGImageAlphaInfo.noneSkipLast : .none).rawValue
        if bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
                                         space: space, bitmapInfo: info), "context for \(type) \(components)×\(bits)")
        let colour: [CGFloat] = switch components {
        case 1: [0.6, 1]
        case 4: [0, 0.75, 0.9, 0, 1]   // CMYK: an orange
        default: [CGFloat(orange.x), CGFloat(orange.y), CGFloat(orange.z), 1]
        }
        ctx.setFillColor(try #require(CGColor(colorSpace: space, components: colour)))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// A one-page PDF filled with the orange (AppKit draws it at any size).
    static func pdf(side: CGFloat) throws -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: side, height: side)
        let consumer = try #require(CGDataConsumer(data: out))
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(srgbRed: CGFloat(orange.x), green: CGFloat(orange.y), blue: CGFloat(orange.z), alpha: 1))
        ctx.fill(box)
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }

    enum Kind { case orange, gray, cmyk }

    /// The covers the stage must show, as files: every format, depth, colour model and size a cover comes in.
    static func fixtures() throws -> [(name: String, data: Data, kind: Kind)] {
        let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, cmyk = CGColorSpace(name: CGColorSpace.genericCMYK)!
        var list: [(String, Data, Kind)] = [
            ("baseline JPEG", try encode(width: 600, height: 600), .orange),
            ("progressive JPEG", try encode(width: 1400, height: 1400,
                                            properties: [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]]), .orange),
            ("CMYK JPEG", try encode(width: 900, height: 900, space: cmyk), .cmyk),
            ("grayscale JPEG", try encode(width: 700, height: 700, space: gray), .gray),
            ("16-bit grayscale PNG", try encode(width: 500, height: 500, space: gray, bits: 16, type: .png), .gray),
            ("16-bit PNG", try encode(width: 800, height: 800, bits: 16, type: .png), .orange),
            ("6000 px JPEG", try encode(width: 6000, height: 6000), .orange),
            ("6000 × 4000 PNG", try encode(width: 6000, height: 4000, type: .png), .orange),
            ("TIFF", try encode(width: 640, height: 640, type: .tiff), .orange),
            ("PDF", try pdf(side: 500), .orange),
        ]
        // HEIC, where this Mac can write it (Apple silicon can; some Intel Macs can't).
        if (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(UTType.heic.identifier) {
            list.append(("HEIC", try encode(width: 1200, height: 1200, type: .heic), .orange))
        }
        return list
    }

    static func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stage-covers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static let item = AlbumStageItem(id: "album", title: "Title", artist: "Artist", artworkKey: "0123456789ab")

    static func expectColour(_ c: SIMD3<Float>, _ kind: Kind, _ name: String) {
        switch kind {
        case .orange: #expect(simd_length(c - orange) < 0.06, "\(name): \(c)")
        case .gray: #expect(abs(c.x - c.y) < 0.03 && abs(c.y - c.z) < 0.03 && c.x > 0.3 && c.x < 0.9, "\(name): \(c)")
        case .cmyk: #expect(c.x > 0.7 && c.x > c.y + 0.3 && c.y > c.z, "\(name): \(c)")
        }
    }

    // MARK: Any file

    @Test("Every kind of cover file the 2D grid shows is a picture on the stage: CMYK, 16-bit, grayscale, progressive, huge, HEIC, PDF")
    func everyFormat() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (index, fixture) in try Self.fixtures().enumerated() {
            let url = dir.appendingPathComponent("cover-\(index).img")   // the artwork store's originals end in .img
            try fixture.data.write(to: url)
            // The 2D grid's way: AppKit reads it.
            #expect(NSImage(contentsOf: url) != nil, "\(fixture.name): the grid shows it")
            for side in [384, 1024] {
                // As the stage makes it: the stage's own texture loader, which may give up and upload by hand.
                let result = try await SharedThreads.off {
                    AlbumStageCoverLoader.cover(for: Self.item, files: [[url]], side: side, spine: false, device: device)
                }
                #expect(result.cover.hasPicture, "\(fixture.name) at \(side): \(result.fallbacks)")
                guard let art = result.cover.art else { continue }
                #expect(art.width == art.height && art.width <= side && art.width >= min(side, 384), "\(fixture.name): \(art.width)")
                Self.expectColour(result.cover.colour, fixture.kind, fixture.name)
            }
        }
    }

    @Test("A picture whose first file won't decode (cut off, empty, junk) shows from its other files")
    func otherFile() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = try Self.encode(width: 600, height: 600)
        let cut = dir.appendingPathComponent("k_600.jpg"), empty = dir.appendingPathComponent("k.img"),
            fine = dir.appendingPathComponent("k_160.jpg")
        try good.prefix(200).write(to: cut)
        try Data().write(to: empty)
        try good.write(to: fine)
        let result = try await SharedThreads.off {
            AlbumStageCoverLoader.cover(for: Self.item, files: [[cut, empty, fine]], side: 384, spine: false, device: device,
                                        textureLoader: Self.patient.loading(device: device))
        }
        #expect(result.cover.hasPicture)
        #expect(result.fallbacks == [.otherFile])
        Self.expectColour(result.cover.colour, .orange, "other file")
    }

    @Test("An album none of whose own picture's files decode shows another edition's picture")
    func otherEditionFile() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let junk = dir.appendingPathComponent("a.img"), other = dir.appendingPathComponent("b.img")
        try Data(repeating: 7, count: 500).write(to: junk)
        try Self.encode(width: 600, height: 600).write(to: other)
        let item = AlbumStageItem(id: "album", title: "T", artist: "A", artworkKey: "a", otherArtworkKeys: ["b"])
        let result = try await SharedThreads.off {
            AlbumStageCoverLoader.cover(for: item, files: [[junk], [other]], side: 384, spine: false, device: device,
                                        textureLoader: Self.patient.loading(device: device))
        }
        #expect(result.cover.hasPicture)
        #expect(result.fallbacks == [.otherEditionFile])
    }

    @Test("An album shown by an edition with no picture uses its other edition's, and says so once")
    func otherEdition() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = dir.appendingPathComponent("b.img")
        try Self.encode(width: 600, height: 600).write(to: other)
        let item = AlbumStageItem(id: "album", title: "T", artist: "A", artworkKey: "b", artworkKeyFromOtherEdition: true)
        let result = try await SharedThreads.off {
            AlbumStageCoverLoader.cover(for: item, files: [[other]], side: 384, spine: false, device: device,
                                        textureLoader: Self.patient.loading(device: device))
        }
        #expect(result.cover.hasPicture && result.fallbacks == [.otherEdition])
    }

    @Test("When ImageIO can't decode a picture, AppKit's way (the 2D grid's) does")
    func appKitDecodes() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("k.img")
        try Self.encode(width: 2000, height: 2000, space: CGColorSpace(name: CGColorSpace.genericCMYK)!).write(to: url)
        let result = try await SharedThreads.off {
            AlbumStageCoverLoader.cover(for: Self.item, files: [[url]], side: 1280, spine: false, device: device,
                                        imageIO: { _ in nil }, textureLoader: Self.patient.loading(device: device))
        }
        #expect(result.cover.hasPicture)
        #expect(result.fallbacks == [.appKitDecoder])
        #expect(result.cover.art?.width == AlbumStageCoverLoader.appKitMaximumSide)
        Self.expectColour(result.cover.colour, .cmyk, "AppKit")
    }

    @Test("AppKit's decode is 8-bit sRGB at no more than 1024 pixels, whatever the file")
    func appKitImage() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (index, fixture) in try Self.fixtures().enumerated() {
            let url = dir.appendingPathComponent("cover-\(index).img")
            try fixture.data.write(to: url)
            let image = try #require(AlbumStageCoverLoader.appKitImage(contentsOf: url), "\(fixture.name)")
            #expect(image.bitsPerComponent == 8 && image.colorSpace?.model == .rgb, "\(fixture.name)")
            #expect(max(image.width, image.height) <= 1024 && min(image.width, image.height) > 0, "\(fixture.name)")
        }
        try Data(repeating: 7, count: 300).write(to: dir.appendingPathComponent("junk.img"))
        #expect(AlbumStageCoverLoader.appKitImage(contentsOf: dir.appendingPathComponent("junk.img")) == nil)
    }

    @Test("A picture with no file on disk, or none that decodes, is a cover without its picture, and says why")
    func nothingToShow() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let none = AlbumStageCoverLoader.cover(for: Self.item, files: [[]], side: 384, spine: false, device: device)
        #expect(!none.cover.hasPicture && none.fallbacks == [.noFile])
        let junk = dir.appendingPathComponent("k.img")
        try Data(repeating: 7, count: 300).write(to: junk)
        let bad = AlbumStageCoverLoader.cover(for: Self.item, files: [[junk]], side: 384, spine: false, device: device)
        #expect(!bad.cover.hasPicture && bad.fallbacks == [.undecodable])
        // An album with no picture at all is no fallback.
        let plain = AlbumStageItem(id: "x", title: "T", artist: "A")
        let blank = try await SharedThreads.off {
            AlbumStageCoverLoader.cover(for: plain, files: [], side: 384, spine: true, device: device,
                                        textureLoader: Self.patient.loading(device: device))
        }
        #expect(!blank.cover.hasPicture && blank.fallbacks.isEmpty && blank.cover.spine != nil)
    }

    // MARK: Any Mac

    static func picture(side: Int = 64) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: CGFloat(orange.x), green: CGFloat(orange.y), blue: CGFloat(orange.z), alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try #require(ctx.makeImage())
    }

    struct Refused: Error {}

    /// The middle pixel of a texture's first level (copied to a shared texture first when the GPU keeps it to itself).
    static func middle(_ texture: MTLTexture, device: MTLDevice) throws -> [UInt8] {
        var readable = texture
        if texture.storageMode == .private {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                             height: texture.height, mipmapped: false)
            d.storageMode = device.hasUnifiedMemory ? .shared : .managed
            let copy = try #require(device.makeTexture(descriptor: d))
            let queue = try #require(device.makeCommandQueue()), buffer = try #require(queue.makeCommandBuffer())
            let blit = try #require(buffer.makeBlitCommandEncoder())
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, to: copy, destinationSlice: 0, destinationLevel: 0,
                      sliceCount: 1, levelCount: 1)
            if copy.storageMode == .managed { blit.synchronize(resource: copy) }
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            readable = copy
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        readable.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(texture.width / 2, texture.height / 2, 1, 1), mipmapLevel: 0)
        return pixel
    }

    static func expectOrange(_ pixel: [UInt8], _ what: String) {
        // Raw sRGB values (204, 51, 26), not converted to linear.
        #expect(abs(Int(pixel[0]) - 204) <= 3 && abs(Int(pixel[1]) - 51) <= 3 && abs(Int(pixel[2]) - 26) <= 3, "\(what): \(pixel)")
    }

    @Test("A texture loader that refuses the options (sRGB off, mipmaps, private storage) is asked again without them")
    func loaderWithoutOptions() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture()
        let (made, asked) = try await SharedThreads.off {
            var asked: [[MTKTextureLoader.Option]] = []
            let picky: AlbumStageCover.TextureLoading = { image, options in
                asked.append(Array(options.keys))
                if options[.generateMipmaps] != nil || options[.textureStorageMode] != nil { throw Refused() }
                return try Self.patient.texture(image, options: options, device: device)
            }
            return (AlbumStageCover.texture(from: image, device: device, loader: picky), asked)
        }
        let texture = try #require(made.texture)
        #expect(made.fallback == .plainLoader)
        #expect(asked.count == 2)
        #expect(!texture.pixelFormat.isSRGB)
        Self.expectOrange(try Self.middle(texture, device: device), "without options")
    }

    @Test("A texture loader that takes a picture only with no options at all gives its raw values, not sRGB-decoded ones")
    func loaderWithNoOptionsAtAll() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture()
        let made = try await SharedThreads.off {
            let bare: AlbumStageCover.TextureLoading = { image, options in
                if !options.isEmpty { throw Refused() }
                return try Self.patient.texture(image, options: [.SRGB: true], device: device)
            }
            return AlbumStageCover.texture(from: image, device: device, loader: bare)
        }
        let texture = try #require(made.texture)
        #expect(made.fallback == .plainLoader)
        #expect(!texture.pixelFormat.isSRGB, "\(texture.pixelFormat.rawValue)")
        Self.expectOrange(try Self.middle(texture, device: device), "no options")
    }

    @Test("A texture loader that refuses every way leaves the picture to be uploaded by hand")
    func loaderRefusesOutright() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture(side: 100)
        let made = AlbumStageCover.texture(from: image, device: device, loader: { _, _ in throw Refused() })
        let texture = try #require(made.texture)
        #expect(made.fallback == .uploadedByHand)
        #expect(texture.width == 100 && texture.mipmapLevelCount > 1)
        Self.expectOrange(try Self.middle(texture, device: device), "by hand")
        // Through a whole cover, with the files: the reason reaches the log.
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("k.img")
        try Self.encode(width: 600, height: 600).write(to: url)
        let result = AlbumStageCoverLoader.cover(for: Self.item, files: [[url]], side: 384, spine: true, device: device,
                                                 textureLoader: { _, _ in throw Refused() })
        #expect(result.cover.hasPicture && result.cover.spine != nil && result.fallbacks == [.uploadedByHand])
    }

    // MARK: Many at once

    /// A cover file for the tests below, in a folder of its own.
    static func coverFile() throws -> (dir: URL, url: URL) {
        let dir = try scratch()
        let url = dir.appendingPathComponent("k.img")
        try encode(width: 900, height: 900).write(to: url)
        return (dir, url)
    }

    @Test("Covers made the old way, many at once on Swift's shared threads, all arrive: the texture loader can't make them wait for each other for good",
          .timeLimit(.minutes(1)))
    func manyAtOnceOnSharedThreads() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let (dir, url) = try Self.coverFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        // As 1.3.5 made them: as many as the stage asks for at once (and twice that), each in a detached task, each
        // waiting on the system's texture loader. With its synchronous call, as many of these as the Mac has cores waited
        // for each other for good (an 8-core Mac: every cover a placeholder, forever). A loader of their own, so the stall
        // they cause is theirs alone.
        let device1 = UncheckedDevice(device: device)
        let loader = SystemTextureLoader()
        let pictures = await withTaskGroup(of: Bool.self) { group in
            for n in 0..<(2 * ProcessInfo.processInfo.activeProcessorCount + 8) {
                group.addTask {
                    await Task.detached(priority: .utility) {
                        let item = AlbumStageItem(id: "album-\(n)", title: "T", artist: "A", artworkKey: "k")
                        return AlbumStageCoverLoader.cover(for: item, files: [[url]], side: 512, spine: false, device: device1.device,
                                                           textureLoader: loader.loading(device: device1.device))
                            .cover.hasPicture
                    }.value
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(pictures.count == 2 * ProcessInfo.processInfo.activeProcessorCount + 8 && pictures.allSatisfy { $0 })
    }

    @Test("Covers asked for many at once, as the stage asks, all arrive with their pictures, made off Swift's shared threads",
          .timeLimit(.minutes(1)))
    func manyAtOnce() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let (dir, url) = try Self.coverFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let device1 = UncheckedDevice(device: device)
        let results = await withTaskGroup(of: AlbumStageCoverResult.self) { group in
            for n in 0..<32 {
                group.addTask {
                    let item = AlbumStageItem(id: "album-\(n)", title: "T", artist: "A", artworkKey: "k")
                    return await AlbumStageCoverLoader.load(for: item, files: [[url]], side: 512, spine: n % 2 == 0, device: device1.device)
                }
            }
            return await group.reduce(into: [AlbumStageCoverResult]()) { $0.append($1) }
        }
        #expect(results.count == 32)
        #expect(results.allSatisfy { $0.cover.hasPicture && $0.cover.art?.width == 512 })
        #expect(results.filter { $0.cover.spine != nil }.count == 16)
    }

    @Test("A texture loader that doesn't answer is given up on, and the picture uploaded by hand")
    func loaderStalls() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture(side: 64)
        var asked = 0
        let made = AlbumStageCover.texture(from: image, device: device, loader: { _, _ in
            asked += 1
            throw AlbumStageCover.LoaderStalled()
        })
        let texture = try #require(made.texture)
        #expect(made.fallback == .loaderStalled && asked == 1)
        Self.expectOrange(try Self.middle(texture, device: device), "after a stall")
    }

    /// Answers held back until let go, as the system's loader holds them while every shared thread is busy.
    final class HeldLoader: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [@Sendable (MTLTexture?, Error?) -> Void] = []
        private(set) var asked = 0
        var holds = true

        func ask(_ image: CGImage, _ device: MTLDevice, _ answer: @escaping @Sendable (MTLTexture?, Error?) -> Void) {
            let now: Bool = lock.withLock {
                asked += 1
                if holds { held.append(answer) }
                return !holds
            }
            if now { answer(AlbumStageCover.uploaded(image, device: device), nil) }
        }

        /// Lets the held answers go (as the loader answers once a thread is free).
        func letGo(_ image: CGImage, _ device: MTLDevice) {
            let answers: [@Sendable (MTLTexture?, Error?) -> Void] = lock.withLock { holds = false; defer { held = [] }; return held }
            for answer in answers { answer(AlbumStageCover.uploaded(image, device: device), nil) }
        }
    }

    @Test("A texture loader that missed its time isn't waited for again until it has answered: one wait, not one a cover")
    func loaderMissedItsTime() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture(side: 64)
        let stand = HeldLoader()
        let loader = SystemTextureLoader(timeout: .milliseconds(200)) { image, _, device, answer in stand.ask(image, device, answer) }
        // It doesn't answer: given up on after its time, the picture uploaded by hand.
        let first = AlbumStageCover.texture(from: image, device: device, loader: loader.loading(device: device))
        #expect(first.texture != nil && first.fallback == .loaderStalled)
        #expect(stand.asked == 1 && loader.isStalled)
        // Until it answers, the covers after it don't wait on it at all.
        for _ in 0..<5 {
            let next = AlbumStageCover.texture(from: image, device: device, loader: loader.loading(device: device))
            #expect(next.texture != nil && next.fallback == .loaderStalled)
        }
        #expect(stand.asked == 1)
        // Its late answer comes: it is asked again, and answers.
        stand.letGo(image, device)
        #expect(!loader.isStalled)
        let after = AlbumStageCover.texture(from: image, device: device, loader: loader.loading(device: device))
        #expect(after.texture != nil && after.fallback == nil && stand.asked == 2)
    }

    @Test("With every one of Swift's shared threads taken, the system's texture loader is waited for no longer than its time, and the cover comes by hand",
          .timeLimit(.minutes(1)))
    func everySharedThreadTaken() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture(side: 256)
        let loader = SystemTextureLoader(timeout: .milliseconds(300))
        let (made, seconds) = try await SharedThreads.off {
            SharedThreads.taken(upTo: 15) {
                let start = Date()
                let made = AlbumStageCover.texture(from: image, device: device, loader: loader.loading(device: device))
                return (made, Date().timeIntervalSince(start))
            }
        }
        // The shared threads are let go after 15 s whatever happens: a caller that waited on them would take that long.
        #expect(seconds < 8, "the caller waited \(seconds) s")
        let texture = try #require(made.texture)
        #expect(made.fallback == .loaderStalled)
        Self.expectOrange(try Self.middle(texture, device: device), "every shared thread taken")
    }

    struct UncheckedDevice: @unchecked Sendable {
        let device: MTLDevice
    }

    // MARK: The log

    @Test("Why a cover fell back is logged once per album, and a plain cover not at all")
    func logOnce() {
        let log = AlbumStageCoverLog()
        #expect(log.note([.otherFile], album: "a", title: "A"))
        #expect(!log.note([.otherFile], album: "a", title: "A"))
        #expect(!log.note([.uploadedByHand], album: "a", title: "A"))
        #expect(log.note([.appKitDecoder, .uploadedByHand], album: "b", title: "B"))
        #expect(!log.note([], album: "c", title: "C"))
        #expect(log.note([.undecodable], album: "c", title: "C"))
    }
}

private extension MTLPixelFormat {
    var isSRGB: Bool { [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(self) }
}
