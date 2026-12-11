//
// Vespertine (this fork): TIDAL writes against the fake TIDAL. Each request as python-tidal sends it; playlist writes carry the
// playlist's etag (If-None-Match) and TIDAL's 412 for a playlist that changed comes back as a refusal; no etag, no write.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal
@testable import VespertineUPnP

@Suite("TIDAL writes", .serialized)
struct TidalWriterTests {
    static let uuid = "5e6f7a8b-0000-4000-8000-00000000c001"

    /// The playlists' state the test's routes keep: an etag per playlist, the writes seen.
    final class Playlists: @unchecked Sendable {
        let lock = NSLock()
        var etag = "\"v1\""
        var sendsETag = true
        /// The playlist changes on TIDAL right after its etag is read.
        var changesAfterRead = false
        var writes: [(method: String, path: String, form: [String: String], query: [String: String], ifNoneMatch: String?)] = []

        func handle(_ request: HTTPRequest) -> HTTPResponse? {
            let path = request.path.split(separator: "/").dropFirst().joined(separator: "/")
            // The fake TIDAL hearts songs itself; albums are hearted here.
            if path.hasPrefix("users/\(FakeTidal.userID)/favorites/albums") { return .status(200) }
            guard path.hasPrefix("playlists/") || path == "users/\(FakeTidal.userID)/playlists" else { return nil }
            return lock.withLock {
                if request.method == "GET", path == "playlists/\(TidalWriterTests.uuid)" {
                    let answer = FakeTidal.json(["uuid": TidalWriterTests.uuid, "title": "Evening"], headers: sendsETag ? [("ETag", etag)] : [])
                    if changesAfterRead { etag = "\"changed\"" }
                    return answer
                }
                if request.method == "GET" { return nil }
                let form = FakeTidal.form(request.body)
                writes.append((request.method, path, form, request.query, request.headers["if-none-match"]))
                if path == "users/\(FakeTidal.userID)/playlists" {
                    return FakeTidal.json(["data": ["uuid": "6f7a8b9c-0000-4000-8000-00000000d001", "title": form["title"] ?? ""]])
                }
                guard request.headers["if-none-match"] == etag else { return FakeTidal.json(["status": 412, "userMessage": "Changed"], status: 412) }
                etag = "\"v\(writes.count + 1)\""
                return .status(200)
            }
        }
    }

    private func rig() async throws -> (FakeTidal, StreamingCore, TidalWriter, Playlists, URL) {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let playlists = Playlists()
        server.change { $0.extraAPI = { playlists.handle($0) } }
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let core = StreamingCore(database: try LibraryDatabase(url: directory.appending(path: "library.sqlite")), credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        let account = try core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))
        return (server, core, TidalWriter(provider: provider), playlists, directory)
    }

    private func finish(_ server: FakeTidal, _ core: StreamingCore, _ directory: URL) {
        core.setEnabled([])
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("Hearting and un-hearting a song and an album")
    func favorites() async throws {
        let (server, core, writer, _, directory) = try await rig()
        defer { finish(server, core, directory) }
        try await writer.setFavorite(true, kind: .track, id: "99900003")
        #expect(server.read(\.favoriteTracks).first == "99900003")
        try await writer.setFavorite(false, kind: .track, id: "99900003")
        #expect(!server.read(\.favoriteTracks).contains("99900003"))
        try await writer.setFavorite(true, kind: .album, id: "88800002")
        #expect(server.requests.contains { $0.method == "POST" && $0.path == "/v1/users/\(FakeTidal.userID)/favorites/albums" && $0.form["albumIds"] == "88800002" })
    }

    @Test("A new playlist: POST users/<id>/playlists with title and description, its uuid read even when wrapped in data")
    func create() async throws {
        let (server, core, writer, playlists, directory) = try await rig()
        defer { finish(server, core, directory) }
        let uuid = try await writer.createPlaylist(title: "Evening", description: "")
        #expect(uuid == "6f7a8b9c-0000-4000-8000-00000000d001")
        let write = try #require(playlists.lock.withLock { playlists.writes.first })
        #expect(write.method == "POST" && write.form["title"] == "Evening" && write.form.keys.contains("description"))
    }

    @Test("Edits carry the playlist's etag: rename, add (comma-joined, onDupes=ADD), remove by index, move with toIndex, delete")
    func edits() async throws {
        let (server, core, writer, playlists, directory) = try await rig()
        defer { finish(server, core, directory) }
        let uuid = Self.uuid
        try await writer.edit(uuid, title: "Night", description: "")
        try await writer.add(trackIDs: ["99900001", "99900002"], to: uuid)
        try await writer.remove(index: 1, from: uuid)
        try await writer.move(from: 2, to: 0, in: uuid)
        try await writer.delete(uuid)
        let writes = playlists.lock.withLock { playlists.writes }
        #expect(writes.map { "\($0.method) \($0.path)" } == [
            "POST playlists/\(uuid)", "POST playlists/\(uuid)/items", "DELETE playlists/\(uuid)/items/1",
            "POST playlists/\(uuid)/items/2", "DELETE playlists/\(uuid)",
        ])
        #expect(writes[0].form["title"] == "Night")
        #expect(writes[1].form["trackIds"] == "99900001,99900002" && writes[1].form["onDupes"] == "ADD")
        #expect(writes[2].query["order"] == "INDEX" && writes[2].query["orderDirection"] == "ASC")
        #expect(writes[3].form["toIndex"] == "0")
        #expect(writes.allSatisfy { $0.ifNoneMatch?.hasPrefix("\"v") == true })
    }

    @Test("A playlist that changed on TIDAL after its etag was read is refused with 412; without an etag nothing is written")
    func conflictsAndNoETag() async throws {
        let (server, core, writer, playlists, directory) = try await rig()
        defer { finish(server, core, directory) }
        playlists.lock.withLock { playlists.changesAfterRead = true }
        do {
            try await writer.add(trackIDs: ["99900001"], to: Self.uuid)
            Issue.record("written to a playlist that had changed")
        } catch let refusal as TidalRefusal {
            #expect(refusal.status == 412)
        }
        playlists.lock.withLock { playlists.changesAfterRead = false; playlists.sendsETag = false; playlists.writes = [] }
        await #expect(throws: TidalMissingETag.self) { try await writer.delete(Self.uuid) }
        #expect(playlists.lock.withLock { playlists.writes.isEmpty }, "no etag, no write")
    }
}
