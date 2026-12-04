// Vespertine: tests for Favorites in 3D: what stands on the stage for a list of songs, as songs and as their albums.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Favorites in 3D")
struct FavoritesStageTests {
    private func song(_ title: String, artist: String, album: String, art: String? = nil) -> Track {
        Track.transient(location: "test:\(album)/\(title)", title: title, artist: artist, album: album, artworkKey: art)
    }

    private func album(_ title: String, artist: String, key: String, art: String?) -> Album {
        Album(key: key, title: title, artist: artist, year: 1959, genre: nil, trackCount: 5, duration: 2_700, artworkKey: art,
              formatSummary: "FLAC · 24/96", codec: "FLAC", maxBitDepth: 24, maxSampleRate: 96_000, isHiRes: true, isDSD: false,
              addedAt: .distantPast, totalSize: 0, sourcePath: nil)
    }

    @Test("A song stands under its own name, in its album's cover")
    func songEntry() {
        let track = song("So What", artist: "Miles Davis", album: "Kind of Blue")
        let entry = FavoritesStage.entry(track, album: album("Kind of Blue", artist: "Miles Davis", key: track.albumKey, art: "cover-kob"))
        #expect(entry.title == "So What")
        #expect(entry.artist == "Miles Davis")
        #expect(entry.byline == "Miles Davis · Kind of Blue")
        #expect(entry.artworkKey == "cover-kob")
        #expect(entry.item.title == "So What")
    }

    @Test("A song's own picture is used before its album's")
    func songOwnPicture() {
        let track = song("So What", artist: "Miles Davis", album: "Kind of Blue", art: "own")
        #expect(FavoritesStage.entry(track, album: album("Kind of Blue", artist: "Miles Davis", key: track.albumKey, art: "cover-kob")).artworkKey == "own")
        #expect(FavoritesStage.entry(track, album: nil).artworkKey == "own")
    }

    @Test("Two songs of one album are two different things on the stage")
    func songsAreDistinct() {
        let a = FavoritesStage.entry(song("So What", artist: "Miles Davis", album: "Kind of Blue"), album: nil)
        let b = FavoritesStage.entry(song("Blue in Green", artist: "Miles Davis", album: "Kind of Blue"), album: nil)
        #expect(a.id != b.id)
    }

    @Test("As albums, each album stands once, where its first song is, holding its songs in the list's order")
    func albumsOnce() {
        let songs = [
            song("So What", artist: "Miles Davis", album: "Kind of Blue"),
            song("Naima", artist: "John Coltrane", album: "Giant Steps"),
            song("Blue in Green", artist: "Miles Davis", album: "Kind of Blue"),
        ]
        let key = songs[0].albumKey
        let albums = FavoritesStage.albums(of: songs, library: [key: album("Kind of Blue", artist: "Miles Davis", key: key, art: "cover-kob")])
        #expect(albums.count == 2)
        #expect(albums[0].entry.id == key)
        #expect(albums[0].entry.title == "Kind of Blue")
        #expect(albums[0].entry.artworkKey == "cover-kob")
        #expect(albums[0].entry.format == "FLAC · 24/96 · 1959")
        #expect(albums[0].entry.isHiRes)
        #expect(albums[0].songs.map(\.title) == ["So What", "Blue in Green"])
        // An album the library doesn't list (yet) still stands, named by its song.
        #expect(albums[1].entry.title == "Giant Steps")
        #expect(albums[1].entry.artist == "John Coltrane")
        #expect(albums[1].songs.map(\.title) == ["Naima"])
    }

    @Test("No songs, nothing on the stage")
    func empty() {
        #expect(FavoritesStage.albums(of: [], library: [:]).isEmpty)
    }
}
