//
// Vespertine: what the album stage is given to find an album's cover: every picture of the album's editions, and every
// file of each picture, best first.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VespertineLibrary

@Suite("Album stage pictures")
struct StageArtworkTests {
    private func album(_ key: String, artwork: String?) -> Album {
        Album(key: key, title: "Blue Train (1957) [\(key)]", artist: "John Coltrane", year: 1957, genre: nil, trackCount: 5,
              duration: 2500, artworkKey: artwork, formatSummary: "FLAC", codec: "FLAC", maxBitDepth: 24, maxSampleRate: 96_000,
              isHiRes: true, isDSD: false, addedAt: .now, totalSize: 1, sourcePath: nil)
    }

    @Test("A family's pictures: the representative's first, then any other edition's, each once; none when no edition has one")
    func familyKeys() {
        let family = { (keys: [String?]) in
            AlbumFamily(title: "Blue Train", artist: "John Coltrane", year: 1957,
                        editions: keys.enumerated().map { album("e\($0.offset)", artwork: $0.element) })
        }
        #expect(family(["a", "b", "a", nil, "c"]).artworkKeys == ["a", "b", "c"])
        // The album shown has no picture (a rescan in progress, a file without one): another edition's stands in.
        #expect(family([nil, nil, "b"]).artworkKeys == ["b"])
        #expect(family([nil, nil]).artworkKeys.isEmpty)
    }

    @Test("A family's card shows the representative's picture, else another edition's (a file without one beside its TIDAL copy)")
    func familyCardKey() {
        let edition = { (title: String, artwork: String?) in
            Album(key: "the vesper quartet\u{1F}\(title.lowercased())", title: title, artist: "The Vesper Quartet", year: 2025,
                  genre: nil, trackCount: 4, duration: 160, artworkKey: artwork, formatSummary: "FLAC", codec: "FLAC",
                  maxBitDepth: 16, maxSampleRate: 44_100, isHiRes: false, isDSD: false, addedAt: .now, totalSize: 1, sourcePath: nil)
        }
        let families = AlbumFamilies.group([edition("Obsidian Hours (Remastered)", nil), edition("Obsidian Hours", "tidal-cover")])
        #expect(families.count == 1 && families[0].editions.count == 2)
        #expect(families[0].representative.artworkKey == nil)
        #expect(families[0].artworkKey == "tidal-cover")
        let own = AlbumFamilies.group([edition("Obsidian Hours (Remastered)", "file-cover"), edition("Obsidian Hours", "tidal-cover")])
        #expect(own[0].artworkKey == "file-cover", "the representative's own picture comes first")
        #expect(AlbumFamilies.group([edition("Obsidian Hours (Remastered)", nil), edition("Obsidian Hours", nil)])[0].artworkKey == nil)
    }

    private func png(_ side: Int) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    @Test("Every file of a picture that is on disk, best first for the size asked, each once")
    func candidateFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stage-art-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ArtworkStore(directory: dir)
        let key = try #require(store.store(try png(1200)))
        let original = store.originalURL(key), t600 = store.thumbnailURL(key, size: 600), t160 = store.thumbnailURL(key, size: 160)
        // A big picture: the original, then the thumbnails from the largest down.
        #expect(store.candidateURLs(for: key, minimumSize: 1024) == [original, t600, t160])
        // A small one: the thumbnail that is big enough, then the original, then the smaller thumbnail.
        #expect(store.candidateURLs(for: key, minimumSize: 384) == [t600, original, t160])
        #expect(store.candidateURLs(for: key, minimumSize: 100) == [t160, original, t600])
        // A file that is gone isn't offered.
        try FileManager.default.removeItem(at: t600)
        #expect(store.candidateURLs(for: key, minimumSize: 384) == [original, t160])
        #expect(store.candidateURLs(for: "000000000000", minimumSize: 384).isEmpty)
    }
}
