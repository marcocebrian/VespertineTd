//
// Vespertine: artwork loading with an in-memory cache.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import VespertineLibrary
import VespertineTidal
import VespertineVisualizer
import SwiftUI

@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, NSImage>()
    private var colors: [String: Color] = [:]
    /// One fetch per final TIDAL image URL: album pages show many rows with the same cover.
    private var tidalLoads: [String: Task<NSImage?, Never>] = [:]
    private let fetch: @Sendable (URL) async throws -> (Data, URLResponse)
    var store: ArtworkStore?
    /// The visualizer's decoded pictures (up to 2048 px, 8-bit sRGB) by artwork key.
    private let visualizerPictures = NSCache<NSString, CGImage>()

    init(fetch: @escaping @Sendable (URL) async throws -> (Data, URLResponse) = { try await TidalCDN.session.data(from: $0) }) {
        self.fetch = fetch
        cache.countLimit = 600; visualizerPictures.countLimit = 8
    }

    /// Pictures that are never written anywhere (a song a control app sent came with one): the last few, by a key made here.
    private var memoryOnly: [(key: String, image: NSImage)] = []
    static let memoryOnlyLimit = 8

    /// Keeps `image` in memory under a new key, for as long as it is among the last few kept.
    func keepInMemory(_ image: NSImage) -> String {
        let key = "memory-\(UUID().uuidString)"
        memoryOnly.append((key, image))
        if memoryOnly.count > Self.memoryOnlyLimit { memoryOnly.removeFirst(memoryOnly.count - Self.memoryOnlyLimit) }
        return key
    }

    func cached(_ key: String, size: Int) -> NSImage? {
        cache.object(forKey: "\(key)_\(size)" as NSString) ?? memoryOnly.first { $0.key == key }?.image
    }

    /// Whether TIDAL covers (`tidal:<image uuid>` keys) may be fetched: only while TIDAL is switched on.
    var fetchesTidalCovers = false

    func image(_ key: String, size: Int) async -> NSImage? {
        if let hit = cached(key, size: size) { return hit }
        if key.hasPrefix("memory-") { return nil }
        if key.hasPrefix("tidal:") { return await tidalCover(String(key.dropFirst("tidal:".count)), key: key, size: size) }
        if key.hasPrefix(Self.tidalImagePrefix) { return await tidalImage(String(key.dropFirst(Self.tidalImagePrefix.count)), key: key, size: size) }
        guard let store else { return nil }
        let url = store.url(for: key, minimumSize: size)
        let image = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: url) }.value
        if let image { cache.setObject(image, forKey: "\(key)_\(size)" as NSString) }
        return image
    }

    /// A TIDAL cover, from TIDAL's image server at the nearest size it serves; kept in memory only.
    private func tidalCover(_ uuid: String, key: String, size: Int) async -> NSImage? {
        guard fetchesTidalCovers, !uuid.isEmpty else { return nil }
        let served = [160, 320, 640, 1280].first { $0 >= size } ?? 1280
        return await tidalPicture(TidalCatalog.coverURL(uuid, size: served), key: key, size: size)
    }

    /// Keys of TIDAL pictures given as a full URL (mix covers): `tidal-image:<https URL>`.
    static let tidalImagePrefix = "tidal-image:"

    static func tidalImageKey(_ url: URL?) -> String? { url.map { tidalImagePrefix + $0.absoluteString } }

    /// A TIDAL picture by URL, fetched only over HTTPS from a TIDAL host; kept in memory only.
    private func tidalImage(_ string: String, key: String, size: Int) async -> NSImage? {
        guard fetchesTidalCovers, let url = URL(string: string), url.scheme == "https", let host = url.host(),
              ["tidal.com", "tidalhifi.com"].contains(where: { host == $0 || host.hasSuffix(".\($0)") }) else { return nil }
        return await tidalPicture(url, key: key, size: size)
    }

    /// Fetches and decodes a TIDAL picture once for every caller asking for the same final URL. The shared task is not a child of
    /// any row's view task, so scrolling one cover away does not cancel it for the other rows that still show it.
    private func tidalPicture(_ url: URL, key: String, size: Int) async -> NSImage? {
        let cacheKey = "\(key)_\(size)" as NSString
        if let running = tidalLoads[url.absoluteString] {
            guard let image = await running.value else { return nil }
            cache.setObject(image, forKey: cacheKey)
            return image
        }
        let running = Task.detached(priority: .userInitiated) { [fetch] () -> NSImage? in
            guard let (data, response) = try? await fetch(url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return NSImage(data: data)
        }
        tidalLoads[url.absoluteString] = running
        let image = await running.value
        tidalLoads[url.absoluteString] = nil
        if let image { cache.setObject(image, forKey: cacheKey) }
        return image
    }

    /// The picture for the visualizer, if it is in memory.
    func cachedVisualizerPicture(_ key: String) -> CGImage? { visualizerPictures.object(forKey: key as NSString) }

    /// The picture for the visualizer: the best file stored for `key`, decoded off the main thread to something the GPU
    /// takes whatever its format, depth or size. Nil when no file of the key can be decoded (never remembered, so the next
    /// ask tries again).
    func visualizerPicture(_ key: String) async -> CGImage? {
        if let hit = cachedVisualizerPicture(key) { return hit }
        guard let store else { return nil }
        let urls = [store.url(for: key, minimumSize: VisualizerArtworkImage.maximumSide), store.originalURL(key)]
            + ArtworkStore.thumbnailSizes.reversed().map { store.thumbnailURL(key, size: $0) }
        let picture = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                if let image = VisualizerArtworkImage.load(contentsOf: url) { return image }
            }
            return nil
        }.value
        if let picture { visualizerPictures.setObject(picture, forKey: key as NSString) }
        return picture
    }

    /// Average colour of the artwork (for the ambient glow behind Now Playing).
    func averageColor(_ key: String) async -> Color? {
        if let c = colors[key] { return c }
        guard let image = await image(key, size: 160),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.interpolationQuality = .medium
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = Color(.sRGB, red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
        colors[key] = color
        return color
    }
}

struct ArtworkView: View {
    let key: String?
    var size: Int = 600
    var cornerRadius: CGFloat = 6
    var placeholderTitle: String? = nil
    var placeholderSymbolSize: CGFloat = 28

    @State private var image: NSImage?

    var body: some View {
        // Always a square the size the layout gives it: the image fills and is cropped to it, so a
        // non-square cover (wide scans, box sets) can never widen its card or overlap its neighbours.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .task(id: key) {
            guard let key else { image = nil; return }
            image = ArtworkCache.shared.cached(key, size: size)
            if image == nil {
                let loaded = await ArtworkCache.shared.image(key, size: size)
                guard !Task.isCancelled else { return }
                image = loaded
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Palette.raised, Palette.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note")
                .font(.system(size: placeholderSymbolSize, weight: .ultraLight))
                .foregroundStyle(Palette.text3)
        }
    }
}
