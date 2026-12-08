//
// Vespertine: TIDAL (unofficial, beta). Two things the first pass against a real TIDAL account showed. An account whose only
// name is its email address read "Signed in as TIDAL · Max"; it now reads "Signed in · Max". And a song played from a
// catalogue page (an album that isn't in My Collection, an artist, a search) had no cover in Now Playing, the transport, Up
// Next or on the phone, because nothing in the library has its picture; its cover is now fetched when it starts, kept in
// memory only, and found by the song. Nothing here reaches a network.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
import VespertineStreaming
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL: what the live pass found") @MainActor
struct TidalLivePassTests {
    // MARK: An account with no name

    @Test("An account whose only name is its email reads “Signed in · Max”, never “Signed in as TIDAL”")
    func namelessAccount() {
        var state = StreamingModel.AccountState()
        state.session = .signedIn(user: "")
        #expect(TidalStatus.line(state, waitingUntil: nil, ceiling: .max) == "Signed in · Max")
        state.limit = .lossless
        #expect(TidalStatus.line(state, waitingUntil: nil, ceiling: .max) == "Signed in · Lossless")
        state.session = .signedIn(user: "vesper.listener")
        #expect(TidalStatus.line(state, waitingUntil: nil, ceiling: .max) == "Signed in as vesper.listener · Lossless")
        // The sign-in sheet's last step says the same.
        #expect(TidalStatus.signedIn("", tier: "Max") == "Signed in · Max")
        #expect(TidalStatus.signedIn("vesper.listener", tier: "Max") == "Signed in as vesper.listener · Max")
    }

    // MARK: Covers of catalogue songs

    /// A small picture, as TIDAL's image server sends one.
    static func picture(_ color: NSColor) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<4 { for y in 0..<4 { rep.setColor(color, atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])!
    }

    static let coverA = "aaaaaaaa-1111-2222-3333-444444444444"
    static let coverB = "bbbbbbbb-1111-2222-3333-444444444444"

    /// Catalogue songs as an album or search page plays them: transient tracks of the TIDAL account's source.
    static func songs(_ covers: [String?]) -> (songs: [StreamedSong], tracks: [Track]) {
        let songs = covers.enumerated().map { index, cover in
            StreamedSong(id: "9\(index)", title: "Song \(index)", album: "Album", albumId: "77", duration: 60, suffix: "flac", coverArt: cover)
        }
        return (songs, songs.map { $0.transientTrack(provider: Tidal.providerID, account: "acct", sourceID: 7) })
    }

    @Test("A catalogue song's cover is fetched once a cover when it starts, kept in memory, and found by the song")
    func coversFound() async {
        let covers = CatalogueCovers()
        let (songs, tracks) = Self.songs([Self.coverA, Self.coverA, Self.coverB, nil])
        #expect(tracks.allSatisfy { covers.key(for: $0) == nil }, "nothing before they play")
        let asked = Locked<[String]>([])
        await covers.remember(songs, as: tracks, startAt: 2) { uuid in
            asked.withLock { $0.append(uuid) }
            return Self.picture(uuid == Self.coverA ? .orange : .blue)
        }
        #expect(asked.withLock { $0 } == [Self.coverB, Self.coverA], "the song that starts first, each cover once")
        let first = try? #require(covers.key(for: tracks[0]))
        #expect(first != nil)
        #expect(covers.key(for: tracks[1]) == first, "one cover, one picture")
        #expect(covers.key(for: tracks[2]) != nil && covers.key(for: tracks[2]) != first)
        #expect(covers.key(for: tracks[3]) == nil, "a song with no cover has none")
        if let first { #expect(ArtworkCache.shared.cached(first, size: 600) != nil, "kept in memory") }
        #expect(first?.hasPrefix("memory-") == true, "never written to the artwork store")

        // Played again: nothing is fetched twice while the pictures are still in memory.
        await covers.remember(songs, as: tracks, startAt: 0) { uuid in
            asked.withLock { $0.append(uuid) }
            return nil
        }
        #expect(asked.withLock { $0.count } == 2)
    }

    @Test("A cover TIDAL doesn't send, or sends broken, leaves the song without one")
    func coverMissing() async {
        let covers = CatalogueCovers()
        let (songs, tracks) = Self.songs([Self.coverA, Self.coverB])
        await covers.remember(songs, as: tracks, startAt: 0) { uuid in uuid == Self.coverA ? nil : Data("not a picture".utf8) }
        #expect(covers.key(for: tracks[0]) == nil)
        #expect(covers.key(for: tracks[1]) == nil)
    }

    // MARK: Now Playing's format mark

    @Test("Now Playing's format mark follows what TIDAL sent once the song plays, not what TIDAL lists")
    func markFollowsDelivery() {
        // Listed as hi-res FLAC, as TIDAL lists a Max album's songs.
        let track = StreamedSong(id: "1", title: "Time", duration: 60, suffix: "flac", bitDepth: 24, coverArt: nil)
            .transientTrack(provider: Tidal.providerID, account: "acct", sourceID: 7)
        #expect(FormatMark.nowPlaying(track, delivered: nil)?.text == "HI-RES LOSSLESS", "before it plays: what TIDAL lists")
        func sent(_ quality: StreamQuality, _ codec: String, _ depth: Int?, _ rate: Int?, atmos: Bool = false) -> StreamDelivery {
            StreamDelivery(service: "TIDAL", quality: quality, asked: quality, codec: codec, bitDepth: depth, sampleRate: rate, isAtmos: atmos,
                           rewrapped: codec == "FLAC", fileExtension: codec == "FLAC" ? "flac" : "m4a")
        }
        #expect(FormatMark.nowPlaying(track, delivered: sent(.max, "FLAC", 24, 96_000))?.text == "HI-RES LOSSLESS")
        #expect(FormatMark.nowPlaying(track, delivered: sent(.lossless, "FLAC", 16, 44_100))?.text == "LOSSLESS",
                "the listener chose Lossless: CD quality played, not hi-res")
        #expect(FormatMark.nowPlaying(track, delivered: sent(.high, "AAC", nil, 44_100)) == nil, "AAC is lossy: no lossless mark")
        #expect(FormatMark.nowPlaying(track, delivered: sent(.max, "E-AC-3", nil, 48_000, atmos: true))?.text == "DOLBY ATMOS")
    }

    @Test("The library's own picture of an album wins; a catalogue song outside it gets its kept cover")
    func libraryWins() {
        let (_, tracks) = Self.songs([Self.coverA])
        #expect(AppModel.artworkKey(tracks[0], album: "library-cover", catalogue: "memory-x") == "library-cover")
        #expect(AppModel.artworkKey(tracks[0], album: nil, catalogue: "memory-x") == "memory-x")
        #expect(AppModel.artworkKey(tracks[0], album: nil, catalogue: nil) == nil)
        // A control app's song keeps only the picture it came with.
        var received = Track.transient(location: "http://example.invalid/a.flac", title: "From an app", artist: nil, album: nil, duration: 1)
        received.artworkKey = "memory-received"
        #expect(AppModel.artworkKey(received, album: "library-cover", catalogue: "memory-x") == "memory-received")
    }
}
