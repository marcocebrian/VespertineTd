// Vespertine: a song you have as a file and on TIDAL is one song (Settings › Library › TIDAL › "Treat local and TIDAL copies
// as one"). Lists show it once, the file plays whichever copy was asked for, and TIDAL's copy plays when the file can't.
// "Not the Same Song" parts them, and Undo (taking that back) joins them again. Off, every copy is its own song.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
import VespertineLibrary
import VespertineStreaming
import VespertineTidal
@testable import Vespertine

@Suite("Local and TIDAL copies as one", .serialized) @MainActor
struct TidalCopiesAppTests {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-tidal-copies-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func defaults(in root: URL) throws -> UserDefaults {
        try #require(UserDefaults(suiteName: root.appendingPathComponent("defaults.plist").path))
    }

    @Test("On by default only while TIDAL is on; a choice made stands either way")
    func setting() throws {
        let root = try scratch()
        defer { removeScratch(root) }
        let defaults = try defaults(in: root)
        defer { defaults.removePersistentDomain(forName: root.appendingPathComponent("defaults.plist").path) }
        #expect(!AppSettings(defaults: defaults, dataDirectory: root).treatTidalCopiesAsOne, "TIDAL off: off")
        defaults.set(true, forKey: StreamingCore.enabledKey(Tidal.providerID))
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        #expect(settings.treatTidalCopiesAsOne, "TIDAL on: on")
        settings.treatTidalCopiesAsOne = false
        #expect(!AppSettings(defaults: defaults, dataDirectory: root).treatTidalCopiesAsOne, "turned off, it stays off")
    }

    @Test("One song in lists; the file plays, TIDAL's copy when the file is gone; Not the Same Song parts them; off, two songs")
    func oneSong() async throws {
        let root = try scratch()
        defer { removeScratch(root) }
        let defaults = try defaults(in: root)
        defer { defaults.removePersistentDomain(forName: root.appendingPathComponent("defaults.plist").path) }
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("database"))
        let shares = NetworkShareManager(library: library, settings: settings, dataDirectory: root.appendingPathComponent("database"))
        let player = PlayerController(library: library, settings: settings, shares: shares)
        defer { player.stop() }

        // TIDAL's copy: a 24/96 FLAC. The file: an MP3 of the remaster, which would lose to TIDAL's on quality alone.
        _ = try library.database.addStreamedSource(provider: "tidal", account: "me", name: "TIDAL")
        try library.database.writeStreamedSongs([StreamedSong(id: "9990101", title: "Lantern Theme", artist: "The Vesper Quartet", album: "Obsidian Hours",
                                                              albumArtist: "The Vesper Quartet", albumId: "88800001", trackNumber: 1, duration: 40,
                                                              suffix: "flac", bitDepth: 24, sampleRate: 96_000, channels: 2, isrc: "QZVSP2600110")],
                                                provider: "tidal", account: "me")
        var file = Track.transient(location: "/nowhere/The Vesper Quartet/Obsidian Hours (Remastered)/01 Lantern Theme.mp3",
                                   title: "Lantern Theme (Remastered)", artist: "The Vesper Quartet", album: "Obsidian Hours (Remastered)", duration: 40.4)
        file.filePath = file.location; file.albumArtist = "The Vesper Quartet"; file.codec = "MP3"; file.sampleRate = 44_100; file.bitrate = 320
        file = try await library.database.writer.write { [file] db in
            var inserted = file
            try inserted.insert(db)
            return inserted
        }
        let tidal = try #require(try library.database.allTracks().first { $0.isStreamed })
        let fileID = try #require(file.id), tidalID = try #require(tidal.id)

        // Off: two songs, each plays as itself.
        library.linksStreamedCopies = false
        await library.relinkCopies()
        #expect(library.songs(listing: [file, tidal]).count == 2)

        library.linksStreamedCopies = true
        await library.relinkCopies()
        #expect(library.copyPartner(of: file)?.location == tidal.location)
        #expect(library.copyPartner(of: tidal)?.location == file.location)
        #expect(library.songs(listing: [file, tidal]).count == 1, "listed once (Favorites, search, Songs)")
        #expect(library.songs(listing: [tidal]).first?.all.count == 2, "its copies a click away")
        #expect(library.playsInsteadOfItsLink(file), "a list shows the file")

        // The file plays, whichever copy was asked for (a TIDAL playlist's song, History).
        player.play([tidal])
        #expect(player.queue.map(\.track.location) == [file.location])
        player.play([file])
        #expect(player.queue.map(\.track.location) == [file.location])
        // A copy asked for by hand plays as itself.
        player.play([tidal], exactly: [tidal.location])
        #expect(player.queue.map(\.track.location) == [tidal.location])

        // The file gone: TIDAL's copy plays in its place.
        try await library.database.writer.write { db in try db.execute(sql: "UPDATE track SET isMissing = 1 WHERE id = ?", arguments: [fileID]) }
        await library.relinkCopies()
        #expect(!library.playsInsteadOfItsLink(try #require(library.copyPartner(of: tidal))))
        player.play([tidal])
        #expect(player.queue.map(\.track.location) == [tidal.location])
        try await library.database.writer.write { db in try db.execute(sql: "UPDATE track SET isMissing = 0 WHERE id = ?", arguments: [fileID]) }

        // Not the Same Song: two songs again, kept apart; taken back, one song again.
        await library.setNotSameSong(true, file: fileID, streamed: tidalID)
        #expect(library.copyPartner(of: tidal) == nil)
        #expect(library.songs(listing: [file, tidal]).count == 2)
        player.play([tidal])
        #expect(player.queue.map(\.track.location) == [tidal.location])
        await library.relinkCopies()
        #expect(library.copyPartner(of: tidal) == nil, "never linked again")
        await library.setNotSameSong(false, file: fileID, streamed: tidalID)
        #expect(library.copyPartner(of: tidal)?.location == file.location)

        // Switched off: every copy is its own song again.
        library.linksStreamedCopies = false
        await library.relinkCopies()
        #expect(library.copyPartner(of: tidal) == nil)
        #expect(library.songs(listing: [file, tidal]).count == 2)
    }
}
