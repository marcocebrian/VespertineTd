//
// Vespertine (this fork): TIDAL writes made in Vespertine wait in the library (they survive a quit), are sent in order when
// TIDAL can be reached, and meet TIDAL's own changes by its rules: TIDAL wins, adds and removes are applied again, moves are
// skipped. Through the real writer and provider, against the fake TIDAL with playlists that keep an etag.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal
@testable import VespertineUPnP

/// TIDAL's playlists and hearts as far as the queue sees them: items, an etag that changes with each write, conflicts on demand.
private final class PlaylistTidal: @unchecked Sendable {
    let lock = NSLock()
    var playlists: [String: [String]] = [:]
    var versions: [String: Int] = [:]
    var favorites: [String] = []
    /// Writes to answer 412 before the playlist changes behind Vespertine's back.
    var conflicts = 0
    var rateLimited = false
    var created = 0
    /// Every write, "METHOD path".
    var writes: [String] = []
    /// Reads of a playlist's items (the queue's pulls and its look before a remove).
    var itemReads: [String] = []

    static func uuid(_ n: Int) -> String { String(format: "5e6f7a8b-0000-4000-8000-%012d", n) }

    func handle(_ request: HTTPRequest) -> HTTPResponse? {
        let path = request.path.split(separator: "/").dropFirst().joined(separator: "/")
        let parts = path.split(separator: "/").map(String.init)
        let method = request.method
        let form = FakeTidal.form(request.body)
        return lock.withLock { () -> HTTPResponse? in
            if rateLimited, method != "GET" { return HTTPResponse(status: 429, headers: [("Retry-After", "60"), ("Content-Length", "0")]) }
            if parts.first == "users", parts.count >= 3, parts[2] == "favorites" {
                writes.append("\(method) \(path)")
                favorites.append("\(method) \(parts.dropFirst(3).joined(separator: "/")) \(form.values.sorted().joined(separator: ","))")
                return .status(200)
            }
            if parts.first == "users", parts.count == 3, parts[2] == "playlists", method == "POST" {
                writes.append("\(method) \(path)")
                created += 1
                let uuid = Self.uuid(900 + created)
                playlists[uuid] = []; versions[uuid] = 1
                return FakeTidal.json(["uuid": uuid, "title": form["title"] ?? ""])
            }
            guard parts.first == "playlists", parts.count >= 2 else { return nil }
            let uuid = parts[1]
            guard var items = playlists[uuid] else { return FakeTidal.json(["status": 404, "userMessage": "Not found"], status: 404) }
            let etag = "\"v\(versions[uuid] ?? 0)\""
            if method == "GET" {
                if parts.count == 3 {
                    itemReads.append(uuid)
                    let entries: [Any] = items.map { ["type": "track", "item": ["id": Int($0)!, "title": "Song \($0)", "streamReady": true]] }
                    return FakeTidal.json(["limit": 100, "offset": 0, "totalNumberOfItems": entries.count, "items": entries])
                }
                return FakeTidal.json(["uuid": uuid, "title": "List"], headers: [("ETag", etag)])
            }
            writes.append("\(method) \(path)")
            if conflicts > 0 || request.headers["if-none-match"] != etag {
                conflicts = max(0, conflicts - 1)
                versions[uuid, default: 0] += 1   // someone changed it on TIDAL
                return FakeTidal.json(["status": 412, "userMessage": "Changed"], status: 412)
            }
            switch (method, parts.count) {
            case ("POST", 3): items += (form["trackIds"] ?? "").split(separator: ",").map(String.init)
            case ("DELETE", 4): items.remove(at: Int(parts[3])!)
            case ("POST", 4): let moved = items.remove(at: Int(parts[3])!); items.insert(moved, at: Int(form["toIndex"]!)!)
            case ("DELETE", 2): playlists[uuid] = nil; return .status(200)
            default: break
            }
            playlists[uuid] = items
            versions[uuid, default: 0] += 1
            return .status(200)
        }
    }

    func items(_ uuid: String) -> [String]? { lock.withLock { playlists[uuid] } }
}

@Suite("TIDAL sync queue", .serialized)
struct TidalSyncQueueTests {
    private struct Rig {
        let server: FakeTidal
        let tidal: PlaylistTidal
        let core: StreamingCore
        let database: LibraryDatabase
        let writer: TidalWriter
        let account: String
        let directory: URL

        func queue(_ database: LibraryDatabase? = nil) -> TidalSyncQueue {
            TidalSyncQueue(database: database ?? self.database, writer: writer, account: account)
        }

        /// A linked playlist: TIDAL's `uuid` holding `items`, and the library's playlist standing for it.
        func playlist(_ uuid: String, _ items: [String]) throws -> Int64 {
            tidal.lock.withLock { tidal.playlists[uuid] = items; tidal.versions[uuid] = 1 }
            let local = try #require(try database.createPlaylist(name: uuid).id)
            try database.linkStreamedPlaylist(remoteID: uuid, playlistId: local, provider: Tidal.providerID, account: account)
            return local
        }

        var writes: [String] { tidal.lock.withLock { tidal.writes } }
    }

    private func rig(file: URL? = nil) async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let tidal = PlaylistTidal()
        server.change { $0.extraAPI = { tidal.handle($0) } }
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: file ?? directory.appending(path: "library.sqlite"))
        let core = StreamingCore(database: database, credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        let account = try core.accounts(Tidal.providerID).first?.streamedAccount?.account ?? core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))
        return Rig(server: server, tidal: tidal, core: core, database: database, writer: TidalWriter(provider: provider), account: account, directory: directory)
    }

    private func finish(_ rig: Rig) {
        rig.core.setEnabled([])
        rig.server.stop()
        try? FileManager.default.removeItem(at: rig.directory)
    }

    private let user = "users/\(FakeTidal.userID)"

    @Test("Ops are sent in the order they were made")
    func order() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let p1 = PlaylistTidal.uuid(1)
        let list = try rig.playlist(p1, ["1"])
        let queue = rig.queue()
        try await queue.enqueue(.favorite(kind: .track, id: "5", on: true))
        try await queue.enqueue(.add(playlist: list, trackIds: ["7"]))
        try await queue.enqueue(.favorite(kind: .album, id: "9", on: false))
        #expect(await queue.pendingCount == 3)
        let report = await queue.drain()
        #expect(report.sent == 3 && report.skipped.isEmpty && report.dropped == 0 && !report.stopped)
        #expect(rig.writes == ["POST \(user)/favorites/tracks", "POST playlists/\(p1)/items", "DELETE \(user)/favorites/albums/9"])
        #expect(await queue.pendingCount == 0)
        #expect(rig.tidal.items(p1) == ["1", "7"])
    }

    @Test("Ops survive a quit: a queue on the reopened library sends them, in order")
    func persists() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let database = try LibraryDatabase(url: file)
            try TidalSyncQueue.enqueue(.favorite(kind: .track, id: "1", on: true), in: database)
            try TidalSyncQueue.enqueue(.favorite(kind: .track, id: "2", on: false), in: database)
        }
        let rig = try await rig(file: file)
        defer { finish(rig) }
        let queue = rig.queue()
        #expect(await queue.pendingCount == 2)
        #expect(TidalSyncQueue.pending(in: rig.database) == [.favorite(kind: .track, id: "1", on: true), .favorite(kind: .track, id: "2", on: false)])
        _ = await queue.drain()
        #expect(rig.writes == ["POST \(user)/favorites/tracks", "DELETE \(user)/favorites/tracks/2"])
    }

    @Test("An add refused for a changed playlist (412): the playlist is read again into the library, then the add is sent again")
    func addConflict() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let p1 = PlaylistTidal.uuid(1)
        let list = try rig.playlist(p1, ["99900001", "99900002"])
        rig.tidal.lock.withLock { rig.tidal.conflicts = 1 }
        let queue = rig.queue()
        try await queue.enqueue(.add(playlist: list, trackIds: ["99900003"]))
        let report = await queue.drain()
        #expect(rig.tidal.lock.withLock { rig.tidal.itemReads } == [p1], "pulled once")
        #expect(rig.tidal.items(p1) == ["99900001", "99900002", "99900003"])
        #expect(report.sent == 1 && report.skipped.isEmpty)
        let pulled = try rig.database.tracks(in: try #require(try rig.database.playlists().first { $0.id == list }))
        #expect(pulled.compactMap { $0.streamRef?.id } == ["99900001", "99900002"], "the library has TIDAL's version it was fitted to")
    }

    @Test("A move refused for a changed playlist (412): pulled, skipped, and reported")
    func moveConflict() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let p1 = PlaylistTidal.uuid(1)
        let list = try rig.playlist(p1, ["1", "2", "3"])
        rig.tidal.lock.withLock { rig.tidal.conflicts = 1 }
        let queue = rig.queue()
        try await queue.enqueue(.move(playlist: list, from: 0, to: 2))
        let report = await queue.drain()
        #expect(rig.tidal.lock.withLock { rig.tidal.itemReads } == [p1])
        #expect(rig.tidal.items(p1) == ["1", "2", "3"])
        #expect(report.skipped.count == 1 && report.sent == 0)
        #expect(await queue.pendingCount == 0)
    }

    @Test("Removing the same song twice (a double click) removes it once: the second finds it gone and sends nothing")
    func doubleRemove() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let p1 = PlaylistTidal.uuid(1)
        let list = try rig.playlist(p1, ["10", "11", "12"])
        let queue = rig.queue()
        try await queue.enqueue(.remove(playlist: list, trackId: "11", index: 1))
        try await queue.enqueue(.remove(playlist: list, trackId: "11", index: 1))
        _ = await queue.drain()
        #expect(rig.tidal.items(p1) == ["10", "12"])
        #expect(rig.writes == ["DELETE playlists/\(p1)/items/1"])
    }

    @Test("A remove finds the song by its id nearest the index it had (the list moved on TIDAL meanwhile)")
    func removeNearest() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let p1 = PlaylistTidal.uuid(1)
        let list = try rig.playlist(p1, ["5", "9", "6", "9", "7"])
        let queue = rig.queue()
        try await queue.enqueue(.remove(playlist: list, trackId: "9", index: 4))
        _ = await queue.drain()
        #expect(rig.tidal.items(p1) == ["5", "9", "6", "7"])
    }

    @Test("A playlist deleted on TIDAL: its ops are dropped and reported, and the library's playlist becomes a plain one")
    func deletedOnTidal() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let gone = PlaylistTidal.uuid(2)
        let list = try rig.playlist(gone, ["1"])
        rig.tidal.lock.withLock { rig.tidal.playlists[gone] = nil }
        let queue = rig.queue()
        try await queue.enqueue(.add(playlist: list, trackIds: ["2"]))
        try await queue.enqueue(.remove(playlist: list, trackId: "1", index: 0))
        try await queue.enqueue(.favorite(kind: .track, id: "3", on: true))
        let report = await queue.drain()
        #expect(report.dropped == 2 && report.sent == 1)
        #expect(!report.skipped.isEmpty)
        #expect(try rig.database.streamedPlaylistRemoteID(playlistId: list, provider: Tidal.providerID) == nil)
        #expect(try rig.database.playlists().contains { $0.id == list }, "the playlist stays, unlinked")
    }

    @Test("While TIDAL asks to wait, draining stops with every op kept")
    func backoff() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        rig.tidal.lock.withLock { rig.tidal.rateLimited = true }
        let queue = rig.queue()
        try await queue.enqueue(.favorite(kind: .track, id: "1", on: true))
        try await queue.enqueue(.favorite(kind: .track, id: "2", on: true))
        let report = await queue.drain()
        #expect(report.stopped && report.sent == 0)
        #expect(report.error != nil)
        #expect(await queue.pendingCount == 2)
    }

    @Test("Signed out (no writer), nothing is sent and every op waits for the next sign-in")
    func noWriter() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let queue = TidalSyncQueue(database: rig.database)
        try await queue.enqueue(.favorite(kind: .track, id: "1", on: true))
        let report = await queue.drain()
        #expect(report.stopped && report.sent == 0)
        #expect(rig.writes.isEmpty)
        await queue.use(rig.writer, account: rig.account)
        #expect(await queue.drain().sent == 1)
    }

    @Test("A playlist made in Vespertine is created on TIDAL and linked; what was added before it existed follows")
    func create() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let local = try #require(try rig.database.createPlaylist(name: "Road").id)
        let queue = rig.queue()
        try await queue.enqueue(.createPlaylist(localId: local, title: "Road", description: ""))
        try await queue.enqueue(.add(playlist: local, trackIds: ["4"]))
        let report = await queue.drain()
        #expect(report.sent == 2)
        let made = PlaylistTidal.uuid(901)
        #expect(try rig.database.streamedPlaylistRemoteID(playlistId: local, provider: Tidal.providerID) == made)
        #expect(rig.tidal.items(made) == ["4"])
        #expect(try rig.database.streamedPlaylistIDs(provider: Tidal.providerID).contains(local), "it is one of TIDAL's now")
    }

    @Test("A song is found by its id at the place nearest where it was; a song not there isn't found")
    func nearest() {
        #expect(TidalSyncQueue.nearest("9", to: 4, in: ["5", "9", "6", "9", "7"]) == 3)
        #expect(TidalSyncQueue.nearest("9", to: 0, in: ["5", "9", "6", "9", "7"]) == 1)
        #expect(TidalSyncQueue.nearest("8", to: 0, in: ["5", "9"]) == nil)
    }
}
