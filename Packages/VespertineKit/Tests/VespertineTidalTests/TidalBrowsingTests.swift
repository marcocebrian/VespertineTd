//
// Vespertine (this fork): My Mixes and New Releases. A mix is read in both shapes TIDAL sends (v1 lists and pages), covers
// smallest first; a mix's songs come in order without videos; new releases are the last 180 days of the hearted artists'
// albums, newest first, each once; a mix's cover is fetched only from TIDAL's own https addresses.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal
@testable import VespertineUPnP

@Suite("TIDAL mixes and new releases", .serialized)
struct TidalBrowsingTests {
    @Test("A mix in v1's shape (SMALL, MEDIUM, LARGE) and in a page's (mixImages), covers smallest first")
    func mixShapes() throws {
        let v1 = Data("""
            {"id": "0012ab", "title": "My Mix 1", "subTitle": "The Vesper Quartet and more",
             "images": {"SMALL": {"width": 320, "height": 320, "url": "https://resources.tidal.com/mix/small.jpg"},
                        "MEDIUM": {"width": 640, "height": 640, "url": "https://resources.tidal.com/mix/medium.jpg"},
                        "LARGE": {"width": 1500, "height": 1500, "url": "https://resources.tidal.com/mix/large.jpg"}}}
            """.utf8)
        let mix = try JSONDecoder().decode(TidalMix.self, from: v1)
        #expect(mix.title == "My Mix 1" && mix.images.map(\.width) == [320, 640, 1500])
        #expect(mix.imageURL(minimumWidth: 400)?.lastPathComponent == "medium.jpg")
        #expect(mix.imageURL(minimumWidth: 4000)?.lastPathComponent == "large.jpg")
        let page = Data("""
            {"id": "0034cd", "title": "Daily Discovery", "mixImages": [{"url": "https://resources.tidal.com/b.jpg", "width": 1500},
             {"oops": true}, {"url": "http://resources.tidal.com/plain.jpg", "width": 10}, {"url": "https://resources.tidal.com/a.jpg", "width": 320}]}
            """.utf8)
        let daily = try JSONDecoder().decode(TidalMix.self, from: page)
        #expect(daily.images.map { $0.url.lastPathComponent } == ["plain.jpg", "a.jpg", "b.jpg"], "an unreadable image left out, the rest smallest first")
        #expect(!TidalMix.isValidID("../x") && TidalMix.isValidID("0012ab"))
    }

    @Test("New releases: the last 180 days, newest first, each once, not streamable ones left out")
    func newReleaseWindow() throws {
        func album(_ id: Int, _ date: String, ready: Bool = true) throws -> TidalAlbum {
            try JSONDecoder().decode(TidalAlbum.self, from: Data(#"{"id": \#(id), "title": "A\#(id)", "releaseDate": "\#(date)", "streamReady": \#(ready)}"#.utf8))
        }
        let now = ISO8601DateFormatter().date(from: "2026-12-11T12:00:00Z")!
        let albums = [try album(1, "2026-11-01"), try album(2, "2026-12-01"), try album(3, "2025-01-01"), try album(2, "2026-12-01"),
                      try album(4, "2027-01-01"), try album(5, "2026-10-01", ready: false)]
        #expect(TidalProvider.newReleases(albums, now: now, limit: 50).map(\.id.value) == ["2", "1"])
    }

    @Test("The account's mixes, a mix's songs and a song's radio, read from TIDAL; a cover only from TIDAL's own addresses")
    func mixesFromTidal() async throws {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        defer { server.stop() }
        server.change {
            $0.extraAPI = { request in
                let path = request.path.split(separator: "/").dropFirst().joined(separator: "/")
                if path == "users/\(FakeTidal.userID)/mixes" {
                    return FakeTidal.json(["limit": 50, "offset": 0, "totalNumberOfItems": 2, "items": [
                        ["id": "0012ab", "title": "My Mix 1", "images": [:]], ["id": "../bad", "title": "Bad"]]])
                }
                if path == "tracks/99900002/radio" {
                    return FakeTidal.json(["limit": 100, "offset": 0, "totalNumberOfItems": 4, "items": [
                        ["id": 99900002, "title": "Fireflies", "streamReady": true],
                        ["id": 99900004, "title": "Last Light", "streamReady": true],
                        ["id": 99900007, "title": "Withdrawn Song", "streamReady": false, "allowStreaming": false],
                        ["id": 99900004, "title": "Last Light", "streamReady": true],
                        ["id": 99900001, "title": "Moonlit Path", "streamReady": true]]])
                }
                if path == "tracks/99900002/credits" {
                    return FakeTidal.json([["type": "Producer", "contributors": [["name": "Ada Vesper", "id": 1]]],
                                           ["type": "Mixer", "contributors": []]])
                }
                if path == "tracks/99900002/lyrics" { return FakeTidal.json(["lyrics": "Lanterns low\nover the water"]) }
                if path == "mixes/0012ab/items" {
                    return FakeTidal.json(["limit": 50, "offset": 0, "totalNumberOfItems": 3, "items": [
                        ["type": "track", "item": ["id": 99900002, "title": "Fireflies", "streamReady": true]],
                        ["type": "video", "item": ["id": 1, "title": "A video"]],
                        ["type": "track", "item": ["id": 99900001, "title": "Moonlit Path", "streamReady": true]]]])
                }
                return nil
            }
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-browse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let core = StreamingCore(database: try LibraryDatabase(url: directory.appending(path: "library.sqlite")), credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        defer { core.setEnabled([]) }
        let account = try core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))

        #expect(try await provider.mixes().map(\.id) == ["0012ab"], "an id that can't be part of a path is left out")
        #expect(try await provider.mixSongs("0012ab").map(\.id) == ["99900002", "99900001"])
        await #expect(throws: StreamingError.malformedAnswer) { try await provider.mixSongs("../x") }
        #expect(try await provider.trackRadio("99900002").map(\.id) == ["99900004", "99900001"],
                "the seed, a song twice and one that can't stream are left out")
        await #expect(throws: StreamingError.malformedAnswer) { try await provider.trackRadio("1/../2") }
        #expect(try await provider.song("99900002").title.hasPrefix("Fireflies"))
        let details = try await provider.details("99900002")
        #expect(details.isrc == "ZZVSP2600002" && details.albumID == "88800001" && details.upc == "0000000000017")
        #expect(details.credits.map(\.type) == ["Producer"], "a role with nobody in it is left out")
        #expect(details.lyrics?.hasPrefix("Lanterns") == true)
        #expect(try await provider.details("99900001").lyrics == nil, "no lyrics on TIDAL: none, not a failure")
        await #expect(throws: StreamingError.insecureAddress) { try await provider.mixCover(URL(string: "https://example.com/a.jpg")!) }
        await #expect(throws: StreamingError.insecureAddress) { try await provider.mixCover(URL(string: "http://resources.tidal.com/a.jpg")!) }
    }
}
