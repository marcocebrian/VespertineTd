//
// Tests for arranging playlists by hand: the move rules, and the order that is kept.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Playlist order: the move rules")
struct PlaylistOrderRulesTests {
    @Test("A drag moves a row to the place SwiftUI's onMove names, up or down")
    func dragging() {
        let ids: [Int64] = [1, 2, 3, 4, 5]
        #expect(PlaylistOrder.moving(ids, from: [3], to: 1) == [1, 4, 2, 3, 5])
        #expect(PlaylistOrder.moving(ids, from: [1], to: 4) == [1, 3, 4, 2, 5])
        #expect(PlaylistOrder.moving(ids, from: [0], to: 5) == [2, 3, 4, 5, 1])
        #expect(PlaylistOrder.moving(ids, from: [4], to: 0) == [5, 1, 2, 3, 4])
        #expect(PlaylistOrder.moving(ids, from: [1, 2], to: 5) == [1, 4, 5, 2, 3])
        // Dropped where it already is: nothing changes.
        #expect(PlaylistOrder.moving(ids, from: [2], to: 2) == ids)
        #expect(PlaylistOrder.moving(ids, from: [2], to: 3) == ids)
    }

    @Test("Move Up and Move Down step one place, and stop at the ends")
    func stepping() {
        let ids: [Int64] = [10, 20, 30]
        #expect(PlaylistOrder.moving(20, by: -1, in: ids) == [20, 10, 30])
        #expect(PlaylistOrder.moving(20, by: 1, in: ids) == [10, 30, 20])
        #expect(PlaylistOrder.moving(10, by: -1, in: ids) == ids)
        #expect(PlaylistOrder.moving(30, by: 1, in: ids) == ids)
        #expect(PlaylistOrder.moving(99, by: 1, in: ids) == ids)
        #expect(PlaylistOrder.canMove(10, by: -1, in: ids) == false)
        #expect(PlaylistOrder.canMove(10, by: 1, in: ids))
        #expect(PlaylistOrder.canMove(30, by: 1, in: ids) == false)
        #expect(PlaylistOrder.canMove(30, by: -1, in: ids))
        #expect(PlaylistOrder.canMove(99, by: 1, in: ids) == false)
    }

    @Test("Playlists the sidebar doesn't show keep their places when the shown ones are arranged")
    func hiddenOnesStay() {
        // 2 and 4 are not shown (say, TIDAL's); the shown 1, 3, 5, 6 are put in a new order.
        let all: [Int64] = [1, 2, 3, 4, 5, 6]
        #expect(PlaylistOrder.applying([6, 5, 3, 1], to: all) == [6, 2, 5, 4, 3, 1])
        #expect(PlaylistOrder.applying([1, 3, 5, 6], to: all) == all)
        // A shown id the full list doesn't have is ignored, and a missing one keeps its place.
        #expect(PlaylistOrder.applying([5, 99, 1], to: all) == [5, 2, 3, 4, 1, 6])
    }
}

@Suite("Playlist order: kept in the library")
struct PlaylistOrderStoreTests {
    private func names(_ db: LibraryDatabase) throws -> [String] { try db.playlists().map(\.name) }
    private func id(_ db: LibraryDatabase, _ name: String) throws -> Int64 { try #require(try db.playlists().first { $0.name == name }?.id) }

    /// Four playlists of the user's own, after the two starter smart playlists.
    private func library() throws -> LibraryDatabase {
        let db = try LibraryDatabase.inMemory()
        for name in ["Road Trip", "Morning", "Jazz", "Zebra"] { try db.createPlaylist(name: name) }
        return db
    }

    @Test("Before anything is dragged, playlists are in the order they were made")
    func creationOrder() throws {
        let db = try library()
        #expect(try names(db) == [Playlist.hiResName, Playlist.suspectName, "Road Trip", "Morning", "Jazz", "Zebra"])
    }

    @Test("A new order is kept, and read back the same")
    func keepsAnOrder() throws {
        let db = try library()
        let all = try db.playlists().compactMap(\.id)
        let reordered = PlaylistOrder.moving(all, from: [5], to: 2)
        try db.setPlaylistOrder(reordered)
        #expect(try db.playlists().compactMap(\.id) == reordered)
        #expect(try names(db) == [Playlist.hiResName, Playlist.suspectName, "Zebra", "Road Trip", "Morning", "Jazz"])
        // The order is a number on each playlist, so it survives closing and opening the library again.
        #expect(try db.playlists().map(\.sortIndex) == Array(0..<6))
    }

    @Test("A playlist made afterwards goes to the end, however the rest are arranged")
    func newOnesAppend() throws {
        let db = try library()
        try db.setPlaylistOrder(try db.playlists().compactMap(\.id).reversed())
        try db.createPlaylist(name: "Aardvark")
        #expect(try names(db) == ["Zebra", "Jazz", "Morning", "Road Trip", Playlist.suspectName, Playlist.hiResName, "Aardvark"])
    }

    @Test("A playlist that is deleted leaves the others in their order")
    func removedOnesDropOut() throws {
        let db = try library()
        try db.setPlaylistOrder([try id(db, "Zebra"), try id(db, "Jazz"), try id(db, "Road Trip"), try id(db, "Morning"),
                                 try id(db, Playlist.hiResName), try id(db, Playlist.suspectName)])
        try db.deletePlaylist(try id(db, "Jazz"))
        #expect(try names(db) == ["Zebra", "Road Trip", "Morning", Playlist.hiResName, Playlist.suspectName])
        try db.createPlaylist(name: "Late")
        #expect(try names(db).last == "Late")
        // Arranging again after a removal still works: the numbers are renewed.
        try db.setPlaylistOrder(try db.playlists().compactMap(\.id).reversed())
        #expect(try names(db).first == "Late")
        #expect(try db.playlists().map(\.sortIndex) == Array(0..<6))
    }

    @Test("Arranging the shown playlists leaves a hidden one where it was")
    func partialOrder() throws {
        let db = try library()
        let hidden = try id(db, "Morning")
        let shown = try db.playlists().compactMap(\.id).filter { $0 != hidden }
        try db.setPlaylistOrder(shown.reversed())
        #expect(try names(db) == ["Zebra", "Jazz", "Road Trip", "Morning", Playlist.suspectName, Playlist.hiResName])
    }

    @Test("Playlists made before there was an order (all numbered 0) take their first order from the one shown")
    func olderLibrary() throws {
        let db = try LibraryDatabase.inMemory()
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM playlist")
            for name in ["Charlie", "Alpha", "Bravo"] {
                try db.execute(sql: "INSERT INTO playlist (name, createdAt, sortIndex) VALUES (?, '2025-01-03 00:00:00.000', 0)", arguments: [name])
            }
        }
        // Shown by name while the numbers tie.
        #expect(try names(db) == ["Alpha", "Bravo", "Charlie"])
        try db.setPlaylistOrder(PlaylistOrder.moving(try db.playlists().compactMap(\.id), from: [2], to: 0))
        #expect(try names(db) == ["Charlie", "Alpha", "Bravo"])
    }

    @Test("A server's playlists that are synced again keep the place they were arranged into; new ones append, gone ones drop out")
    func syncKeepsTheOrder() throws {
        let db = try LibraryDatabase.inMemory()
        _ = try db.addSource(LibrarySource(path: StreamLocation.sourcePath(provider: "fake", account: "a1"), mode: .reference, name: "Server"))
        func sync(_ lists: [StreamedPlaylist]) throws { try db.writeStreamedPlaylists(lists, provider: "fake", account: "a1") }
        try sync([StreamedPlaylist(id: "1", name: "One", songIDs: []), StreamedPlaylist(id: "2", name: "Two", songIDs: []),
                  StreamedPlaylist(id: "3", name: "Three", songIDs: [])])
        try db.createPlaylist(name: "Mine")
        let first = try names(db)
        #expect(first == [Playlist.hiResName, Playlist.suspectName, "One", "Two", "Three", "Mine"])

        try db.setPlaylistOrder(try db.playlists().compactMap(\.id).reversed())
        let arranged = try names(db)
        #expect(arranged == ["Mine", "Three", "Two", "One", Playlist.suspectName, Playlist.hiResName])

        // The server renames one, drops one, and adds one.
        try sync([StreamedPlaylist(id: "1", name: "One (renamed)", songIDs: []), StreamedPlaylist(id: "3", name: "Three", songIDs: []),
                  StreamedPlaylist(id: "4", name: "Four", songIDs: [])])
        #expect(try names(db) == ["Mine", "Three", "One (renamed)", Playlist.suspectName, Playlist.hiResName, "Four"])
    }
}
