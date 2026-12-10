// Vespertine: covers in song lists. Songs, Favorites, playlists and search show each song's cover beside its title (View ›
// Covers in Song Lists, on by default); an album's own page doesn't, every song there has the album's. The pictures are made
// small off the main thread and kept, so scrolling a long list decodes each cover once and never a full-size one.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VespertineLibrary
@testable import Vespertine

@Suite("Covers in song lists") @MainActor
struct SongListCoversTests {
    private func defaults() -> UserDefaults {
        let name = "SongListCoversTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SongListCovers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A plain JPEG `side` pixels square.
    private func jpeg(side: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.5, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test("On by default, and the choice is kept")
    func settingKept() {
        let defaults = defaults()
        let settings = AppSettings(defaults: defaults, dataDirectory: FileManager.default.temporaryDirectory)
        #expect(settings.songListCovers)
        settings.songListCovers = false
        #expect(!AppSettings(defaults: defaults, dataDirectory: FileManager.default.temporaryDirectory).songListCovers)
    }

    @Test("Songs, Favorites, playlists and search show covers; an album's page and the switch turned off don't")
    func whichTables() {
        for kind in [TrackTableKind.songs, .favorites, .playlist, .search] {
            #expect(TrackTable.showsCovers(setting: true, kind: kind, showAlbum: true), "\(kind)")
            #expect(!TrackTable.showsCovers(setting: false, kind: kind, showAlbum: true), "\(kind)")
        }
        #expect(!TrackTable.showsCovers(setting: true, kind: .album, showAlbum: false))
        #expect(!TrackTable.showsCovers(setting: true, kind: .playlist, showAlbum: false))
    }

    @Test("A row's cover is made small (for a Retina screen) from the store's smallest file, and kept")
    func thumbnailSmallAndKept() async throws {
        let store = ArtworkStore(directory: try directory())
        let key = try #require(store.store(try jpeg(side: 1400)))
        let cache = ArtworkCache()
        cache.store = store
        #expect(cache.cachedRowCover(key, side: RowCover.side) == nil)
        let picture = try #require(await cache.rowCover(key, side: RowCover.side))
        let pixels = Int(RowCover.side * 2)
        #expect(max(picture.width, picture.height) <= pixels)
        #expect(max(picture.width, picture.height) >= pixels / 2)
        // Kept: the next row with this cover (an album's songs side by side) is drawn at once, from the same picture.
        let again = try #require(cache.cachedRowCover(key, side: RowCover.side))
        #expect(again === picture)
    }

    @Test("Rows asking for one cover together read it once")
    func oneReadForManyRows() async throws {
        let store = ArtworkStore(directory: try directory())
        let key = try #require(store.store(try jpeg(side: 900)))
        let cache = ArtworkCache()
        cache.store = store
        async let a = cache.rowCover(key, side: RowCover.side)
        async let b = cache.rowCover(key, side: RowCover.side)
        async let c = cache.rowCover(key, side: RowCover.side)
        let pictures = await [a, b, c].compactMap { $0 }
        #expect(pictures.count == 3)
        #expect(pictures.allSatisfy { $0 === pictures[0] })
        #expect(cache.rowCoverReads == 1)
    }

    @Test("No cover, or a cover whose files are gone: nothing, and no error")
    func noCover() async throws {
        let cache = ArtworkCache()
        cache.store = ArtworkStore(directory: try directory())
        #expect(await cache.rowCover("0123456789abcdef01234567", side: RowCover.side) == nil)
    }

    @Test("A cover held in memory only (a TIDAL catalogue song) is made small too")
    func memoryCover() async throws {
        let cache = ArtworkCache()
        let image = try #require(NSImage(data: try jpeg(side: 640)))
        let key = cache.keepInMemory(image)
        let picture = try #require(await cache.rowCover(key, side: RowCover.side))
        #expect(max(picture.width, picture.height) <= Int(RowCover.side * 2))
    }
}
