//
// Vespertine: a song you have as a file and on TIDAL is one song. Which file and which TIDAL song are the same is found
// first by ISRC (with lengths within 2 s), then by tags: the album's artist and title (an edition label such as
// "(Remastered)" or "[Deluxe Edition]", "&" for "and" and accents aside), then the song's title and length. A link the
// listener says is wrong ("Not the Same Song") is never made again; saying so again undoes that.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Local and TIDAL copies of a song")
struct CopyLinksTests {
    private func file(_ id: Int64, artist: String = "The Vesper Quartet", album: String, _ title: String, seconds: Double = 200,
                      isrc: String? = nil) -> Track {
        var t = Track.stub(path: "/Music/\(artist)/\(album)/\(id) \(title).flac")
        t.id = id; t.artist = artist; t.albumArtist = artist; t.album = album; t.title = title; t.duration = seconds; t.isrc = isrc
        return t
    }

    private func tidal(_ id: Int64, artist: String = "The Vesper Quartet", album: String, _ title: String, seconds: Double = 200,
                       isrc: String? = nil) -> Track {
        var t = Track.transient(location: StreamLocation.location(provider: "tidal", account: "me", id: "\(id)"), title: title,
                                artist: artist, album: album, duration: seconds)
        t.id = id; t.sourceId = 99; t.albumArtist = artist; t.isrc = isrc
        return t
    }

    private func pairs(_ links: [CopyLink]) -> [[Int64]] { links.map { [$0.trackId, $0.otherTrackId] }.sorted { $0[0] < $1[0] } }

    @Test("The same ISRC with lengths within 2 s links a file and its TIDAL song, whatever their tags say")
    func byISRC() {
        let files = [file(1, album: "Obsidian Hours", "Lantern Theme", seconds: 241, isrc: "QZVSP2600110")]
        let near = [tidal(101, album: "Late Night Picks", "Lantern Theme (Single Edit)", seconds: 242.5, isrc: "qz-vsp-26-00110")]
        let links = CopyLinks.match(files: files, streamed: near)
        #expect(pairs(links) == [[1, 101]])
        #expect(links.first?.how == .isrc)
        // Lengths more than 2 s apart: another edit of the recording, not this file.
        let far = [tidal(102, album: "Obsidian Hours", "Lantern Theme", seconds: 251, isrc: "QZVSP2600110")]
        #expect(CopyLinks.match(files: files, streamed: far).filter { $0.how == .isrc }.isEmpty)
    }

    @Test("Without an ISRC: the album's artist and title, its edition label, '&', case and accents aside, then title and length")
    func byTags() {
        let files = [file(1, album: "Obsidian Hours (Remastered)", "Lantern Theme (Remastered)", seconds: 240),
                     file(2, album: "Obsidian Hours (Remastered)", "Brass at Rest - 2025 Remaster", seconds: 181),
                     file(3, artist: "Ash & Ember", album: "Paper Lanterns [Deluxe Edition]", "Kindling", seconds: 200),
                     file(4, artist: "Lumen Fields", album: "Northern Lowlight (Expanded)", "Fjord Lines", seconds: 300),
                     file(5, artist: "Beyoncé", album: "Café Nights", "Résumé", seconds: 150)]
        let streamed = [tidal(101, album: "Obsidian Hours", "Lantern Theme", seconds: 241),
                        tidal(102, album: "Obsidian Hours", "Brass at Rest", seconds: 180),
                        tidal(103, artist: "Ash and Ember", album: "Paper Lanterns", "Kindling", seconds: 201.5),
                        tidal(104, artist: "Lumen Fields", album: "Northern Lowlight", "Fjord Lines", seconds: 303),
                        tidal(105, artist: "Beyonce", album: "Cafe Nights", "Resume", seconds: 150)]
        let links = CopyLinks.match(files: files, streamed: streamed)
        #expect(pairs(links) == [[1, 101], [2, 102], [3, 103], [5, 105]], "Fjord Lines is 3 s longer on TIDAL: not linked")
        #expect(links.allSatisfy { $0.how == .tags })
    }

    @Test("A live take, another album or another artist with the same title is not the same song")
    func notFooled() {
        let files = [file(1, album: "Obsidian Hours", "Lantern Theme (Live)"),
                     file(2, album: "The Best of The Vesper Quartet", "Lantern Theme"),
                     file(3, artist: "Lumen Fields", album: "Obsidian Hours", "Lantern Theme")]
        let streamed = [tidal(101, album: "Obsidian Hours", "Lantern Theme")]
        #expect(CopyLinks.match(files: files, streamed: streamed).isEmpty)
    }

    @Test("Each song is linked once, the closest length first; files and TIDAL songs are never linked among themselves")
    func oneToOne() {
        let files = [file(1, album: "Quiet Brass", "Tarnish", seconds: 201.8), file(2, album: "Quiet Brass", "Tarnish", seconds: 200.2)]
        let streamed = [tidal(101, album: "Quiet Brass", "Tarnish", seconds: 200)]
        #expect(pairs(CopyLinks.match(files: files, streamed: streamed)) == [[2, 101]])
        #expect(CopyLinks.match(files: files, streamed: []).isEmpty)
        #expect(CopyLinks.match(files: [], streamed: streamed).isEmpty)
    }

    @Test("A pair the listener said is not the same song is never linked again")
    func refused() {
        let files = [file(1, album: "Quiet Brass", "Tarnish", isrc: "QZVSP2600220")]
        let streamed = [tidal(101, album: "Quiet Brass", "Tarnish", isrc: "QZVSP2600220")]
        #expect(CopyLinks.match(files: files, streamed: streamed, refused: [CopyLinks.Pair(file: 1, streamed: 101)]).isEmpty)
    }

    @Test("Edition labels and title labels come off; the rest of the name stays")
    func names() {
        #expect(CopyLinks.albumName("Obsidian Hours (Remastered)") == CopyLinks.albumName("obsidian hours"))
        #expect(CopyLinks.albumName("Obsidian Hours [Deluxe Edition]") == CopyLinks.albumName("Obsidian Hours - Expanded Edition"))
        #expect(CopyLinks.albumName("Obsidian Hours (2025 Remaster)") == CopyLinks.albumName("Obsidian Hours"))
        #expect(CopyLinks.albumName("Obsidian Hours, Vol. 2") != CopyLinks.albumName("Obsidian Hours"))
        #expect(CopyLinks.artistName("Ash & Ember") == CopyLinks.artistName("ASH AND EMBER"))
        #expect(CopyLinks.artistName("Beyoncé") == CopyLinks.artistName("Beyonce"))
    }

    // MARK: The table

    private func database() throws -> LibraryDatabase {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CopyLinks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try LibraryDatabase(url: dir.appendingPathComponent("Library.sqlite"))
    }

    /// A file and its TIDAL copy in the library, by the same ISRC: their track IDs.
    private func library(_ database: LibraryDatabase) throws -> (file: Int64, streamed: Int64) {
        try database.addStreamedSource(provider: "tidal", account: "me", name: "TIDAL")
        let song = StreamedSong(id: "9990101", title: "Lantern Theme", artist: "The Vesper Quartet", album: "Obsidian Hours",
                                albumArtist: "The Vesper Quartet", albumId: "88800001", trackNumber: 1, duration: 40, suffix: "flac",
                                bitDepth: 16, sampleRate: 44_100, channels: 2, isrc: "QZVSP2600110", starred: true)
        try database.writeStreamedSongs([song], provider: "tidal", account: "me")
        return try database.writer.write { db in
            var t = file(0, album: "Obsidian Hours (Remastered)", "Lantern Theme (Remastered)", seconds: 40, isrc: "QZVSP2600110")
            t.id = nil
            try t.insert(db)
            let streamed = try #require(try Int64.fetchOne(db, sql: "SELECT id FROM track WHERE location LIKE 'vespertine-stream://%'"))
            return (try #require(t.id), streamed)
        }
    }

    @Test("Links are found from the library and kept in copyLink; a refusal stays, and taking it back links them again")
    func table() throws {
        let database = try database()
        let (fileID, streamedID) = try library(database)
        #expect(try database.copyLinks().isEmpty)

        #expect(try database.linkCopies(streamedSourceIDs: nil) == 1)
        #expect(try database.copyLinks().map { [$0.trackId, $0.otherTrackId] } == [[fileID, streamedID]])
        #expect(try database.copyLinks().first?.how == .isrc)
        #expect(try database.linkCopies(streamedSourceIDs: nil) == 1, "linking again changes nothing")

        try database.setNotSameSong(true, file: fileID, streamed: streamedID)
        #expect(try database.copyLinks().map(\.how) == [.notSame])
        #expect(try database.linkCopies(streamedSourceIDs: nil) == 0, "never linked again")
        #expect(try database.copyLinks().map(\.how) == [.notSame])

        try database.setNotSameSong(false, file: fileID, streamed: streamedID)
        #expect(try database.linkCopies(streamedSourceIDs: nil) == 1)
        #expect(try database.copyLinks().map(\.how) == [.isrc])
    }

    @Test("A link goes with either song: a file removed from the library leaves no link behind")
    func cascade() throws {
        let database = try database()
        let (fileID, _) = try library(database)
        try database.linkCopies(streamedSourceIDs: nil)
        try database.writer.write { db in try db.execute(sql: "DELETE FROM track WHERE id = ?", arguments: [fileID]) }
        #expect(try database.copyLinks().isEmpty)
    }

    @Test("Only the streamed songs of the sources asked for are linked (TIDAL's, not another music server's)")
    func onlyTheseSources() throws {
        let database = try database()
        _ = try library(database)
        #expect(try database.linkCopies(streamedSourceIDs: []) == 0)
        #expect(try database.copyLinks().isEmpty)
    }
}
