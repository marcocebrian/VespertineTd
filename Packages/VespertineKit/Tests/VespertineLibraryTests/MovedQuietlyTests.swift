//
// Vespertine: files that moved on disk (a server renamed an album folder, a case-only rename, tracks merged into another
// album's folder) are found again without a word: the red "Could not read …" banner is for files that exist and can't
// be read, never for ones that are only gone. A song that stays gone through a second complete scan is dropped, logged.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Moved files are found quietly")
struct MovedQuietlyTests {
    private func library(_ files: [String]) async throws -> (LibraryDatabase, LibraryScanner, LibrarySource, URL) {
        let dir = try tempDir()
        for file in files {
            let url = dir.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A different length each, so no two songs look alike to the matcher.
            try makeWAV(url, seconds: 0.5 + Double(abs(file.hashValue % 7)) * 0.1)
        }
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        try await scanner.scan(source)
        return (db, scanner, source, dir)
    }

    private func setPlayCount(_ db: LibraryDatabase, _ id: Int64, _ count: Int) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE track SET playCount = ? WHERE id = ?", arguments: [count, id]) }
    }

    private func id(_ db: LibraryDatabase, endingWith suffix: String) throws -> Int64 {
        try #require(try db.allTracks().first { $0.filePath.hasSuffix(suffix) }?.id)
    }

    @Test("An album folder renamed (case only) is re-found: no banner, favorites, plays and playlists kept")
    func caseOnlyRename() async throws {
        let (db, scanner, source, dir) = try await library(["Breakfast In America (1979)/01.wav", "Breakfast In America (1979)/02.wav", "Other/x.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = try id(db, endingWith: "/01.wav"), two = try id(db, endingWith: "/02.wav")
        let playlist = try db.createPlaylist(name: "Mine")
        try db.append(trackIDs: [two, one], to: try #require(playlist.id))
        try db.setFavorite(true, trackIDs: [one])
        try setPlayCount(db, one, 5)

        try FileManager.default.moveItem(at: dir.appendingPathComponent("Breakfast In America (1979)"),
                                         to: dir.appendingPathComponent("tmp-rename"))
        try FileManager.default.moveItem(at: dir.appendingPathComponent("tmp-rename"),
                                         to: dir.appendingPathComponent("Breakfast in America (1979)"))
        let summary = try await scanner.scan(source)

        #expect(summary.failed.isEmpty)
        #expect(summary.movedTracks.count == 2)
        let tracks = try db.allTracks()
        #expect(tracks.count == 3 && tracks.allSatisfy { !$0.isMissing })
        let first = try #require(tracks.first { $0.filePath.hasSuffix("/Breakfast in America (1979)/01.wav") })
        #expect(first.playCount == 5)
        #expect(try db.favoriteTracks().map(\.id) == [first.id])
        #expect(try db.tracks(in: playlist).map { ($0.filePath as NSString).lastPathComponent } == ["02.wav", "01.wav"])
        #expect(try db.missingSongsSummary().songs == 0)
    }

    @Test("A folder that vanishes while it is being listed (renamed by the server) is not an unreadable folder")
    func folderGoneMidScan() async throws {
        let (db, scanner, source, dir) = try await library(["Old/01.wav", "Old/02.wav", "Keep/k.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = try id(db, endingWith: "/Old/01.wav")
        try db.setFavorite(true, trackIDs: [one])
        let old = dir.appendingPathComponent("Old"), new = dir.appendingPathComponent("New")
        // The folder is renamed after the scan has seen it and before it is read: the listing of it fails "no such folder".
        await scanner.setFolderReader { folder, keys in
            if folder.lastPathComponent == "Old", FileManager.default.fileExists(atPath: old.path) { try FileManager.default.moveItem(at: old, to: new) }
            return try LibraryScanner.contentsOfFolder(folder, keys)
        }
        let summary = try await scanner.scan(source)
        #expect(summary.failed.isEmpty, "gone is not unreadable: \(summary.failed)")

        // The next scan sees the new name and carries everything over.
        await scanner.setFolderReader(LibraryScanner.contentsOfFolder)
        let next = try await scanner.scan(source)
        #expect(next.failed.isEmpty && next.movedTracks.count == 2)
        let moved = try #require(try db.allTracks().first { $0.filePath.hasSuffix("/New/01.wav") })
        #expect(try db.favoriteTracks().map(\.id) == [moved.id])
    }

    @Test("A file that disappears between the listing and the read is not an unreadable file")
    func fileGoneBeforeRead() async throws {
        let (db, scanner, source, dir) = try await library(["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.wav")
        // a.wav changes (so it is read again), and is gone by the time it is.
        try makeWAV(a, seconds: 2)
        await scanner.setReadHook { url in if url.lastPathComponent == "a.wav" { try? FileManager.default.removeItem(at: url) } }
        let summary = try await scanner.scan(source)
        #expect(summary.failed.isEmpty, "gone is not unreadable: \(summary.failed)")
        #expect(try db.missingSongsSummary().songs == 1, "it is missing instead, for a later scan to match or drop")
    }

    @Test("A file that is there and can't be read (permission) is still reported")
    func unreadableStillReported() async throws {
        let (db, scanner, source, dir) = try await library(["a.wav", "b.wav"])
        let b = dir.appendingPathComponent("b.wav")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: b.path); try? FileManager.default.removeItem(at: dir) }
        // b.wav changes (so it is read again) and can't be opened.
        try makeWAV(b, seconds: 2)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: b.path)
        let summary = try await scanner.scan(source)
        #expect(summary.failed == [b.path])
        #expect(try db.missingSongsSummary().songs == 0, "it is there: not missing")
    }

    @Test("A folder that can't be opened (permission) is still reported, and its songs are not marked missing")
    func permissionStillReported() async throws {
        let (db, scanner, source, dir) = try await library(["Locked/a.wav", "b.wav"])
        let locked = dir.appendingPathComponent("Locked")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path); try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let summary = try await scanner.scan(source)
        #expect(summary.failed == [locked.resolvingSymlinksInPath().path])
        #expect(try db.missingSongsSummary().songs == 0)
    }

    @Test("A song still gone on the next complete scan is dropped quietly; the first scan only hides it")
    func goneAndNotFoundIsDropped() async throws {
        let (db, scanner, source, dir) = try await library(["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let b = try id(db, endingWith: "/b.wav")
        let playlist = try db.createPlaylist(name: "Mine")
        try db.append(trackIDs: [b], to: try #require(playlist.id))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("b.wav"))

        let first = try await scanner.scan(source)
        #expect(first.failed.isEmpty && first.dropped == 0)
        #expect(try db.missingSongsSummary().songs == 1, "hidden, not yet dropped: a drive back from a hiccup restores it")

        let second = try await scanner.scan(source)
        #expect(second.failed.isEmpty && second.dropped == 1)
        #expect(try db.missingSongsSummary().songs == 0)
        #expect(try db.allTracks().map { ($0.filePath as NSString).lastPathComponent } == ["a.wav"])
        #expect(try db.tracks(in: playlist).isEmpty)
    }

    @Test("Nothing is dropped when the scan found no music at all (a share that answers empty)")
    func emptyListingDropsNothing() async throws {
        let (db, scanner, source, dir) = try await library(["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["a.wav", "b.wav"] { try FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        _ = try await scanner.scan(source)
        let second = try await scanner.scan(source)
        #expect(second.dropped == 0)
        #expect(try db.missingSongsSummary().songs == 2)
    }

    @Test("A song that was matched to its moved copy on the second scan is moved, not dropped")
    func movedOnSecondScanIsNotDropped() async throws {
        let (db, scanner, source, dir) = try await library(["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let b = dir.appendingPathComponent("b.wav")
        let hidden = dir.appendingPathComponent("b.saved")
        try FileManager.default.moveItem(at: b, to: hidden)
        _ = try await scanner.scan(source)                    // hidden as missing
        let moved = dir.appendingPathComponent("Merged", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: hidden, to: moved.appendingPathComponent("b.wav"))
        let second = try await scanner.scan(source)
        #expect(second.dropped == 0 && second.movedTracks.count == 1)
        #expect(try db.allTracks().count == 2)
    }
}
