//
// Vespertine (this fork): TIDAL writes made in Vespertine (hearts, playlists), kept in the library until sent, sent in order,
// and fitted to TIDAL's own changes: TIDAL wins a conflict (412); adds and removes are applied again, moves are skipped and
// said. The app pulls the account only once nothing waits, so a pull never undoes a write not sent yet.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineLibrary
import VespertineStreaming

/// One write to TIDAL. Playlists are named by the library's playlist id (a new one has no TIDAL uuid until its creation is
/// sent), except a deletion, which outlives the library's playlist.
public enum TidalOp: Codable, Sendable, Equatable {
    case favorite(kind: FavoriteKind, id: String, on: Bool)
    case createPlaylist(localId: Int64, title: String, description: String)
    case edit(playlist: Int64, title: String, description: String)
    case add(playlist: Int64, trackIds: [String])
    case remove(playlist: Int64, trackId: String, index: Int)
    case move(playlist: Int64, from: Int, to: Int)
    case delete(uuid: String)

    public var kind: String {
        switch self {
        case .favorite: "favorite"
        case .createPlaylist: "createPlaylist"
        case .edit: "edit"
        case .add: "add"
        case .remove: "remove"
        case .move: "move"
        case .delete: "delete"
        }
    }

    /// The library playlist the op is about, if any.
    public var playlist: Int64? {
        switch self {
        case .createPlaylist(let id, _, _), .edit(let id, _, _), .add(let id, _), .remove(let id, _, _), .move(let id, _, _): id
        case .favorite, .delete: nil
        }
    }
}

/// What the queue needs of TIDAL: the writes, a playlist's items as TIDAL has them now, and one playlist read again into the
/// library. The writer and the account change with the sign-in.
public protocol TidalWriting: Sendable {
    func setFavorite(_ on: Bool, kind: FavoriteKind, id: String) async throws
    func createPlaylist(title: String, description: String) async throws -> String
    func edit(_ uuid: String, title: String, description: String) async throws
    func add(trackIDs: [String], to uuid: String) async throws
    func remove(index: Int, from uuid: String) async throws
    func move(from: Int, to: Int, in uuid: String) async throws
    func delete(_ uuid: String) async throws
    func playlistTrackIDs(_ uuid: String) async throws -> [String]
    func playlistSongs(_ uuid: String) async throws -> [StreamedSong]
}

extension TidalWriter: TidalWriting {}

public actor TidalSyncQueue {
    public struct DrainReport: Sendable, Equatable {
        public var sent = 0
        /// Ops that couldn't be applied (a move on a changed playlist, a write TIDAL refused), as the listener reads them.
        public var skipped: [String] = []
        /// Ops dropped because their playlist was deleted on TIDAL, or that couldn't be read.
        public var dropped = 0
        /// Draining stopped with ops left (offline, signed out, TIDAL asked to wait), or there was no account to send to.
        public var stopped = false
        /// Why it stopped.
        public var error: String?
        public init() {}
    }

    public static let provider = Tidal.providerID

    private let database: LibraryDatabase
    private var writer: (any TidalWriting)?
    /// The account the writes go to (for linking a playlist created there).
    private var account: String?
    private var draining = false

    public init(database: LibraryDatabase, writer: (any TidalWriting)? = nil, account: String? = nil) {
        self.database = database
        self.writer = writer
        self.account = account
    }

    /// The signed-in account's writer, or nil (signed out, TIDAL off): the ops wait.
    public func use(_ writer: (any TidalWriting)?, account: String?) {
        self.writer = writer
        self.account = account
    }

    public func enqueue(_ op: TidalOp) throws { try Self.enqueue(op, in: database) }

    /// Puts `op` in the library's queue (also with no session: it waits for the next sign-in).
    public static func enqueue(_ op: TidalOp, in database: LibraryDatabase) throws {
        let payload = String(decoding: try JSONEncoder().encode(op), as: UTF8.self)
        try database.enqueueStreamedWrite(provider: provider, kind: op.kind, payload: payload)
    }

    /// The ops waiting in `database`, oldest first.
    public static func pending(in database: LibraryDatabase) -> [TidalOp] {
        ((try? database.streamedPendingWrites(provider: provider)) ?? []).compactMap { try? JSONDecoder().decode(TidalOp.self, from: Data($0.payload.utf8)) }
    }

    public var pendingCount: Int { (try? database.streamedPendingWrites(provider: Self.provider).count) ?? 0 }

    /// Sends what waits, in order. Stops (keeping the ops) at the first sign TIDAL can't be written to now.
    public func drain() async -> DrainReport {
        var report = DrainReport()
        guard !draining else { report.stopped = true; return report }
        guard let writer else {
            report.stopped = pendingCount > 0
            return report
        }
        draining = true
        defer { draining = false }
        while let row = (try? database.streamedPendingWrites(provider: Self.provider))?.first {
            guard let op = try? JSONDecoder().decode(TidalOp.self, from: Data(row.payload.utf8)) else {
                try? database.deleteStreamedWrite(row.id)
                report.dropped += 1
                continue
            }
            do {
                switch try await send(op, writer) {
                case .sent: report.sent += 1
                case .nothing: break
                case .skipped(let why): report.skipped.append(why)
                }
                try? database.deleteStreamedWrite(row.id)
            } catch let refusal as TidalRefusal where refusal.status == 404 && op.playlist != nil {
                report.dropped += dropPlaylist(op.playlist!)
                report.skipped.append(Self.deletedOnTidal(name: playlistName(op.playlist!)))
            } catch let refusal as TidalRefusal where refusal.status != 429 && !refusal.isTokenProblem && !(500...599).contains(refusal.status) {
                // Refused for good (a playlist that isn't the account's, a song TIDAL doesn't have): said, and not kept.
                try? database.deleteStreamedWrite(row.id)
                report.skipped.append(Self.refused(op, refusal))
            } catch {
                // Asked to wait, signed out, offline, no etag, a server error: tried again later, in the same order.
                try? database.bumpStreamedWriteAttempts(row.id)
                report.stopped = true
                report.error = (error as? TidalRefusal)?.asStreamingError.localizedDescription ?? error.localizedDescription
                return report
            }
        }
        return report
    }

    private enum Outcome { case sent, nothing, skipped(String) }

    private func send(_ op: TidalOp, _ writer: any TidalWriting) async throws -> Outcome {
        switch op {
        case .favorite(let kind, let id, let on):
            try await writer.setFavorite(on, kind: kind, id: id)
            return .sent
        case .createPlaylist(let localId, let title, let description):
            guard try database.playlists().contains(where: { $0.id == localId }) else { return .nothing }   // deleted meanwhile
            if try database.streamedPlaylistRemoteID(playlistId: localId, provider: Self.provider) != nil { return .nothing }
            guard let account else { throw StreamingError.signedOut }
            let uuid = try await writer.createPlaylist(title: title, description: description)
            try database.linkStreamedPlaylist(remoteID: uuid, playlistId: localId, provider: Self.provider, account: account)
            return .sent
        case .delete(let uuid):
            do {
                try await retryingOnce(uuid, writer) { try await writer.delete(uuid) }
            } catch let refusal as TidalRefusal where refusal.status == 404 {
                return .nothing   // gone already
            }
            return .sent
        case .edit(let local, let title, let description):
            guard let uuid = try uuid(local) else { return .nothing }
            try await retryingOnce(uuid, writer) { try await writer.edit(uuid, title: title, description: description) }
            return .sent
        case .add(let local, let ids):
            guard let uuid = try uuid(local) else { return .nothing }
            try await retryingOnce(uuid, writer) { try await writer.add(trackIDs: ids, to: uuid) }
            return .sent
        case .remove(let local, let trackId, let index):
            guard let uuid = try uuid(local) else { return .nothing }
            var sent = false
            try await retryingOnce(uuid, writer) {
                // By the song, nearest where it was: the list may have moved, and a second remove of one song finds it gone.
                let items = try await writer.playlistTrackIDs(uuid)
                guard let at = Self.nearest(trackId, to: index, in: items) else { sent = false; return }
                try await writer.remove(index: at, from: uuid)
                sent = true
            }
            return sent ? .sent : .nothing
        case .move(let local, let from, let to):
            guard let uuid = try uuid(local) else { return .nothing }
            do {
                try await writer.move(from: from, to: to, in: uuid)
            } catch let refusal as TidalRefusal where refusal.status == 412 {
                try await pull(uuid, writer)
                return .skipped(Self.moveSkipped(name: playlistName(local)))
            }
            return .sent
        }
    }

    private func uuid(_ local: Int64) throws -> String? {
        try database.streamedPlaylistRemoteID(playlistId: local, provider: Self.provider)
    }

    /// `write`, and once more after reading the playlist again when TIDAL says it changed (412): TIDAL's version wins, and the
    /// op applies to it.
    private func retryingOnce(_ uuid: String, _ writer: any TidalWriting, _ write: () async throws -> Void) async throws {
        do {
            try await write()
        } catch let refusal as TidalRefusal where refusal.status == 412 {
            try await pull(uuid, writer)
            try await write()
        }
    }

    /// TIDAL's version of one playlist, into the library.
    private func pull(_ uuid: String, _ writer: any TidalWriting) async throws {
        guard let account else { return }
        let songs = try await writer.playlistSongs(uuid)
        try database.pullStreamedPlaylist(remoteID: uuid, songs: songs, provider: Self.provider, account: account)
    }

    /// The index of `trackId` in `items` nearest `index`; nil when it isn't there.
    static func nearest(_ trackId: String, to index: Int, in items: [String]) -> Int? {
        items.indices.filter { items[$0] == trackId }.min { abs($0 - index) < abs($1 - index) }
    }

    /// The playlist was deleted on TIDAL: every op for it goes, and the library's playlist becomes a plain one. Returns how many.
    private func dropPlaylist(_ local: Int64) -> Int {
        var dropped = 0
        for row in (try? database.streamedPendingWrites(provider: Self.provider)) ?? [] {
            guard let op = try? JSONDecoder().decode(TidalOp.self, from: Data(row.payload.utf8)), op.playlist == local else { continue }
            try? database.deleteStreamedWrite(row.id)
            dropped += 1
        }
        try? database.unlinkStreamedPlaylist(playlistId: local)
        return dropped
    }

    private func playlistName(_ local: Int64) -> String {
        ((try? database.playlists()) ?? []).first { $0.id == local }?.name ?? String(localized: "a playlist", comment: "Stands for a playlist whose name isn't known.")
    }

    static func deletedOnTidal(name: String) -> String {
        String(localized: "“\(name)” was deleted on TIDAL. Changes to it weren’t sent; it stays here as a plain playlist.",
               comment: "TIDAL sync status. The value is the playlist's name.")
    }

    static func moveSkipped(name: String) -> String {
        String(localized: "A move in “\(name)” was skipped: the playlist had changed on TIDAL.",
               comment: "TIDAL sync status. The value is the playlist's name.")
    }

    static func refused(_ op: TidalOp, _ refusal: TidalRefusal) -> String {
        String(localized: "TIDAL refused a change (\(op.kind)): \(refusal.asStreamingError.localizedDescription)",
               comment: "TIDAL sync status. First value: the kind of change (internal name); second: TIDAL's error.")
    }
}
