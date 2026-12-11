//
// Vespertine (this fork): what the library keeps for writes to a streaming account (TIDAL's playlists and hearts): the queue of
// writes made here and not sent yet, in order, kept across launches; and the link between a library playlist and the account's
// own (upstream's `streamedPlaylist`), made when a playlist created here is created there, and undone when it is deleted
// there. The queue's table is made the first time it is used.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB

public struct StreamedPendingWrite: Sendable, Equatable {
    public var id: Int64
    public var provider: String
    public var kind: String
    /// The write, as JSON (the provider's own encoding).
    public var payload: String
    public var attempts: Int
}

extension LibraryDatabase {
    private static func makeWriteQueue(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS streamedPendingWrite (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                provider TEXT NOT NULL,
                kind TEXT NOT NULL,
                payload TEXT NOT NULL,
                createdAt DATETIME NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0)
            """)
    }

    // MARK: The queue

    @discardableResult
    public func enqueueStreamedWrite(provider: String, kind: String, payload: String, at date: Date = .now) throws -> Int64 {
        try writer.write { db in
            try Self.makeWriteQueue(db)
            try db.execute(sql: "INSERT INTO streamedPendingWrite (provider, kind, payload, createdAt) VALUES (?, ?, ?, ?)",
                           arguments: [provider, kind, payload, date])
            return db.lastInsertedRowID
        }
    }

    /// The writes waiting for `provider`, oldest first.
    public func streamedPendingWrites(provider: String) throws -> [StreamedPendingWrite] {
        try writer.read { db in
            guard try db.tableExists("streamedPendingWrite") else { return [] }
            return try Row.fetchAll(db, sql: "SELECT * FROM streamedPendingWrite WHERE provider = ? ORDER BY id", arguments: [provider]).map {
                StreamedPendingWrite(id: $0["id"], provider: $0["provider"], kind: $0["kind"], payload: $0["payload"], attempts: $0["attempts"])
            }
        }
    }

    public func deleteStreamedWrite(_ id: Int64) throws {
        try writer.write { db in
            guard try db.tableExists("streamedPendingWrite") else { return }
            try db.execute(sql: "DELETE FROM streamedPendingWrite WHERE id = ?", arguments: [id])
        }
    }

    public func bumpStreamedWriteAttempts(_ id: Int64) throws {
        try writer.write { db in
            guard try db.tableExists("streamedPendingWrite") else { return }
            try db.execute(sql: "UPDATE streamedPendingWrite SET attempts = attempts + 1 WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Playlists linked to an account's own

    /// The account's id for a library playlist that stands for one of `provider`'s (its TIDAL uuid); nil for the listener's own.
    public func streamedPlaylistRemoteID(playlistId: Int64, provider: String) throws -> String? {
        let prefix = StreamLocation.sourcePath(provider: provider, account: "")
        return try writer.read { db in
            guard try db.tableExists("streamedPlaylist") else { return nil }
            return try String.fetchOne(db, sql: """
                SELECT streamedPlaylist.remoteId FROM streamedPlaylist JOIN source ON source.id = streamedPlaylist.sourceId
                WHERE streamedPlaylist.playlistId = ? AND substr(source.path, 1, ?) = ?
                """, arguments: [playlistId, prefix.count, prefix])
        }
    }

    /// A playlist made here was made on the account too: from now on it stands for that one, and the account's lists keep it.
    public func linkStreamedPlaylist(remoteID: String, playlistId: Int64, provider: String, account: String) throws {
        let path = StreamLocation.sourcePath(provider: provider, account: account)
        try writer.write { db in
            guard let sourceID = try Int64.fetchOne(db, sql: "SELECT id FROM source WHERE path = ?", arguments: [path]) else { return }
            try db.execute(sql: "DELETE FROM streamedPlaylist WHERE playlistId = ? OR (sourceId = ? AND remoteId = ?)",
                           arguments: [playlistId, sourceID, remoteID])
            try db.execute(sql: "INSERT INTO streamedPlaylist (playlistId, sourceId, remoteId) VALUES (?, ?, ?)", arguments: [playlistId, sourceID, remoteID])
        }
    }

    /// The account's playlist is gone: the library's stays, as the listener's own.
    public func unlinkStreamedPlaylist(playlistId: Int64) throws {
        try writer.write { db in
            guard try db.tableExists("streamedPlaylist") else { return }
            try db.execute(sql: "DELETE FROM streamedPlaylist WHERE playlistId = ?", arguments: [playlistId])
        }
    }

    /// Songs of the account put in the library (or brought up to date there); their library ids by the account's song id.
    @discardableResult
    public func addStreamedSongs(_ songs: [StreamedSong], provider: String, account: String) throws -> [String: Int64] {
        _ = try writeStreamedSongs(songs, provider: provider, account: account)
        return try writer.read { db in
            var ids: [String: Int64] = [:]
            for song in songs {
                let location = StreamLocation.location(provider: provider, account: account, id: song.id)
                if let id = try Int64.fetchOne(db, sql: "SELECT id FROM track WHERE location = ?", arguments: [location]) { ids[song.id] = id }
            }
            return ids
        }
    }

    /// One of the account's playlists as the account has it now: its songs into the library, then its items in that order.
    public func pullStreamedPlaylist(remoteID: String, songs: [StreamedSong], provider: String, account: String) throws {
        _ = try writeStreamedSongs(songs, provider: provider, account: account)
        let path = StreamLocation.sourcePath(provider: provider, account: account)
        try writer.write { db in
            guard let sourceID = try Int64.fetchOne(db, sql: "SELECT id FROM source WHERE path = ?", arguments: [path]),
                  let playlistID = try Int64.fetchOne(db, sql: "SELECT playlistId FROM streamedPlaylist WHERE sourceId = ? AND remoteId = ?",
                                                      arguments: [sourceID, remoteID]) else { return }
            try db.execute(sql: "DELETE FROM playlistItem WHERE playlistId = ?", arguments: [playlistID])
            var position = 0
            for song in songs {
                let location = StreamLocation.location(provider: provider, account: account, id: song.id)
                guard let trackID = try Int64.fetchOne(db, sql: "SELECT id FROM track WHERE location = ?", arguments: [location]) else { continue }
                try PlaylistItem(playlistId: playlistID, trackId: trackID, position: position).insert(db)
                position += 1
            }
        }
    }
}
