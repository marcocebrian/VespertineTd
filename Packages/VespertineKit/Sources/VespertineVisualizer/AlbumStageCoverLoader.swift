//
// Vespertine: an album's cover for the stage, had whatever it takes: every file of its picture (and of its other
// editions' pictures) in turn, ImageIO and then AppKit to decode it (the way the 2D grid does), and the texture loader
// with its options, without them, and by hand. Any cover the grid can show, the stage shows. Each way out of the plain
// one is noted once per album in the system log, so a Mac where covers don't show tells why.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalKit
import os

/// A way an album's cover came other than the plain one (its picture's first file, decoded by ImageIO, made a texture by
/// the system's texture loader with all its options), or why it came without its picture.
public enum AlbumStageCoverFallback: String, Sendable, Hashable, CaseIterable {
    /// The album shown has no picture of its own; another edition's is used.
    case otherEdition = "another edition's picture (the album shown has none)"
    /// No file of the album's own picture decoded; another edition's picture did.
    case otherEditionFile = "another edition's picture (no file of its own decoded)"
    /// The picture's first file didn't decode; another of its files (the original or a thumbnail) did.
    case otherFile = "another file of the picture (the first didn't decode)"
    /// ImageIO couldn't decode the picture; AppKit's NSImage (the 2D grid's way) could.
    case appKitDecoder = "decoded by NSImage (ImageIO couldn't)"
    /// The texture loader refused the picture with its options (sRGB off, mipmaps, private storage); it took it with fewer.
    case plainLoader = "texture loader took it only without its options"
    /// The texture loader refused the picture however asked; its bytes were uploaded by hand.
    case uploadedByHand = "uploaded by hand (texture loader refused it)"
    /// The texture loader didn't answer in time; the bytes were uploaded by hand.
    case loaderStalled = "uploaded by hand (texture loader didn't answer)"
    /// None of the picture's files is on disk.
    case noFile = "no file of the picture is on disk: no picture"
    /// No file of the picture decodes.
    case undecodable = "no file of the picture decodes: no picture"
    /// The picture decoded but no texture could be made of it.
    case noTexture = "no texture could be made: no picture"
}

/// A cover and the ways it came other than the plain one.
public struct AlbumStageCoverResult: @unchecked Sendable {
    public let cover: AlbumStageCover
    public let fallbacks: [AlbumStageCoverFallback]
}

public enum AlbumStageCoverLoader {
    /// The longest side a picture decoded by AppKit is drawn at (it is cropped to the side asked for afterwards).
    public static let appKitMaximumSide = 1024

    public typealias Decoder = @Sendable (URL) -> CGImage?

    /// Where every cover is made, one at a time: a thread of its own, never one of the shared threads Swift's tasks run
    /// on, since decoding and the texture loader block the thread they run on.
    static let queue = DispatchQueue(label: "org.szeremeta.vespertine.album-stage-covers", qos: .utility)

    /// `cover(for:files:side:spine:device:)`, made on the covers' own thread; the caller's thread is free meanwhile.
    public static func load(for item: AlbumStageItem, files: [[URL]], side: Int, spine: Bool,
                            device: MTLDevice) async -> AlbumStageCoverResult {
        let device = UncheckedDevice(device: device)
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: cover(for: item, files: files, side: side, spine: spine, device: device.device))
            }
        }
    }

    private struct UncheckedDevice: @unchecked Sendable {
        let device: MTLDevice
    }

    /// An album's cover for the stage, made off the main thread. `files`: the files of each of its pictures, one list a
    /// picture, its own first (`ArtworkStore.candidateURLs`), best file first.
    public static func cover(for item: AlbumStageItem, files: [[URL]], side: Int, spine: Bool, device: MTLDevice,
                             imageIO: Decoder = { VisualizerArtworkImage.load(contentsOf: $0) },
                             appKit: Decoder = { appKitImage(contentsOf: $0) },
                             textureLoader: AlbumStageCover.TextureLoading? = nil) -> AlbumStageCoverResult {
        var fallbacks: [AlbumStageCoverFallback] = []
        if item.artworkKeyFromOtherEdition, item.artworkKey != nil { fallbacks.append(.otherEdition) }
        var image: CGImage?
        if item.artworkKey != nil {
            let found = picture(from: files, imageIO: imageIO, appKit: appKit)
            image = found.image
            fallbacks += found.fallbacks
        }
        let made = AlbumStageCover.prepared(image: image, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                            spine: spine, device: device, loader: textureLoader)
        fallbacks += made.fallbacks
        return AlbumStageCoverResult(cover: made.cover, fallbacks: fallbacks)
    }

    /// The first of `files` that decodes, by ImageIO and failing that by AppKit, and how it was had.
    static func picture(from files: [[URL]], imageIO: Decoder, appKit: Decoder)
        -> (image: CGImage?, fallbacks: [AlbumStageCoverFallback]) {
        var fallbacks: [AlbumStageCoverFallback] = []
        let existing = files.map { $0.filter { FileManager.default.fileExists(atPath: $0.path) } }
        guard existing.contains(where: { !$0.isEmpty }) else { return (nil, [.noFile]) }
        // ImageIO through every file first (it is the quicker and keeps the most of the picture), then AppKit.
        for byAppKit in [false, true] {
            for (picture, urls) in existing.enumerated() {
                for (index, url) in urls.enumerated() {
                    guard let image = byAppKit ? appKit(url) : imageIO(url) else { continue }
                    if picture > 0 { fallbacks.append(.otherEditionFile) } else if index > 0 { fallbacks.append(.otherFile) }
                    if byAppKit { fallbacks.append(.appKitDecoder) }
                    return (image, fallbacks)
                }
            }
        }
        return (nil, [.undecodable])
    }

    /// The picture in `url` as AppKit (NSImage, as the 2D grid shows it) reads it, drawn as 8-bit sRGB at no more than
    /// `maximumSide` on its long side. Nil when AppKit can't read it either.
    public static func appKitImage(contentsOf url: URL, maximumSide: Int = appKitMaximumSide) -> CGImage? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        // Its size in pixels: its largest bitmap, or its size in points for a picture drawn at any size (PDF).
        var width = image.representations.map(\.pixelsWide).max() ?? 0
        var height = image.representations.map(\.pixelsHigh).max() ?? 0
        if width <= 0 || height <= 0 { width = Int(image.size.width.rounded()); height = Int(image.size.height.rounded()) }
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, Double(maximumSide) / Double(max(width, height)))
        let w = max(1, Int((Double(width) * scale).rounded())), h = max(1, Int((Double(height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.current = previous
        return ctx.makeImage()
    }
}

/// Tells the system log, once per album, why its cover came another way than the plain one.
public final class AlbumStageCoverLog: @unchecked Sendable {
    public static let shared = AlbumStageCoverLog()
    private static let log = Logger(subsystem: "org.szeremeta.vespertine.player", category: "albumStage")
    private let lock = NSLock()
    private var told: Set<String> = []

    public init() {}

    /// Logs `fallbacks` for the album `id` (titled `title`) unless that album was logged already; returns whether it was
    /// logged now.
    @discardableResult
    public func note(_ fallbacks: [AlbumStageCoverFallback], album id: String, title: String) -> Bool {
        guard !fallbacks.isEmpty else { return false }
        lock.lock()
        let first = told.insert(id).inserted
        lock.unlock()
        guard first else { return false }
        let why = fallbacks.map(\.rawValue).joined(separator: "; ")
        Self.log.notice("Album stage cover of \(title, privacy: .private) (\(id, privacy: .private)): \(why, privacy: .public)")
        return true
    }
}
