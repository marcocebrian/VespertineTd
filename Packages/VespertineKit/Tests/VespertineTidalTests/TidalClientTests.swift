//
// Vespertine: TIDAL's private API against the fake TIDAL on 127.0.0.1, with the fictional catalogue in Fixtures/api: reading
// TIDAL's answers leniently, a track as a streamed song, walking lists a page at a time, the account's playlists and hearts,
// search, album and artist pages, covers, and every request through the one gate with the token in a header.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL API")
struct TidalClientTests {
    struct Rig {
        let server: FakeTidal
        let client: TidalClient
        let auth: TidalAuth
        let gate: RequestGate
        let events: Locked<[RequestGate.Event]>
        let credential: TidalCredential
    }

    private func rig() async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let store = MemoryCredentialStore()
        let clock = TestClock()
        let events = Locked<[RequestGate.Event]>([])
        let gate = RequestGate(onEvent: { event in events.withLock { $0.append(event) } })
        let pair = server.issue()
        let credential = TidalCredential(method: .page, clientID: FakeTidal.pkceClient.id, userID: FakeTidal.userID, countryCode: "NL",
                                         userName: "vesper.listener", accessToken: pair.access, refreshToken: pair.refresh,
                                         expiresAt: clock.now.addingTimeInterval(3600))
        try store.save(try JSONEncoder().encode(credential), provider: Tidal.providerID, account: "acct")
        let http = TidalHTTP(session: TidalHTTP.makeSession(timeout: 20), gate: gate)
        let auth = TidalAuth(account: "acct", store: store, client: FakeTidal.credentials, endpoints: server.endpoints, http: http,
                             now: { clock.now }, pause: { _ in })
        return Rig(server: server, client: TidalClient(auth: auth, http: http, endpoints: server.endpoints), auth: auth, gate: gate,
                   events: events, credential: credential)
    }

    private func catalogue() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: FakeTidal.fixture("api/catalogue.json"))) as! [String: Any]
    }

    private func tracks() throws -> [TidalTrack] {
        let data = try JSONSerialization.data(withJSONObject: try catalogue()["tracks"]!)
        return try JSONDecoder().decode([TidalTrack].self, from: data)
    }

    // MARK: Reading TIDAL's answers

    @Test("Tracks are read with number and string ids, their best tier, Atmos, and whether TIDAL streams them")
    func readTracks() throws {
        let tracks = try tracks()
        #expect(tracks.map(\.id.value) == ["99900001", "99900002", "99900003", "99900004", "99900005", "99900006", "99900007"])
        #expect(tracks[0].bestTier == .hiResLossless, "hi-res is told by the HIRES_LOSSLESS tag even when audioQuality says LOSSLESS")
        #expect(tracks[1].bestTier == .hiResLossless)
        #expect(tracks[3].bestTier == .lossless)
        #expect(tracks[5].bestTier == .high)
        #expect(tracks[1].hasAtmos)
        #expect(!tracks[0].hasAtmos)
        #expect(!tracks[6].isStreamable)
        #expect(tracks[0].isStreamable)
        #expect(tracks[1].artistName == "The Vesper Quartet, Lena Marsh", "the main artist first")
    }

    @Test("A track becomes a streamed song with the format TIDAL lists, its ISRC, cover, disc and gain")
    func songs() throws {
        let tracks = try tracks()
        let hires = tracks[0].song()
        #expect(hires.id == "99900001")
        #expect(hires.title == "Moonlit Path")
        #expect(hires.suffix == "flac")
        #expect(hires.bitDepth == 24)
        #expect(hires.sampleRate == nil, "TIDAL lists no rate for hi-res; the stream tells it")
        #expect(hires.isrc == "ZZVSP2600001")
        #expect(hires.coverArt == "1a2b3c4d-0000-4000-8000-00000000a001")
        #expect(hires.albumId == "88800001")
        #expect(hires.duration == 301)
        #expect(hires.replayGain?.trackGain == -7.25)
        #expect(hires.size == 0)

        #expect(tracks[1].song().title == "Fireflies (Quartet Version)")
        let lossless = tracks[4].song()
        #expect(lossless.suffix == "flac" && lossless.bitDepth == 16 && lossless.sampleRate == 44_100)
        #expect(lossless.discNumber == 2)
        let lossy = tracks[5].song()
        #expect(lossy.suffix == "m4a")
        #expect(lossy.bitDepth == nil)
        #expect(lossy.bitrate == 320)
        #expect(StreamedSong.format(suffix: lossy.suffix, bitDepth: lossy.bitDepth).codec == "AAC")

        let albums = try JSONDecoder().decode([TidalAlbum].self, from: JSONSerialization.data(withJSONObject: try catalogue()["albums"]!))
        let withAlbum = tracks[3].song(album: albums[1], starred: true)
        #expect(withAlbum.year == 2019)
        #expect(withAlbum.albumArtist == "Lena Marsh", "a featured artist is not the album's")
        #expect(withAlbum.starred)
        #expect(albums[2].year == 2021)
    }

    @Test("An item of a page in a shape this doesn't know is left out, not the whole page")
    func lenientPage() throws {
        let data = Data(#"{"limit": 10, "offset": 0, "totalNumberOfItems": 3, "items": [{"id": 1, "title": "One"}, {"title": "no id"}, {"id": "3"}]}"#.utf8)
        let page = try JSONDecoder().decode(TidalPage<TidalTrack>.self, from: data)
        #expect(page.items.map(\.id.value) == ["1", "3"])
        #expect(page.totalNumberOfItems == 3)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(TidalTrack.self, from: Data(#"{"id": ""}"#.utf8)) }
    }

    // MARK: Requests

    @Test("Favorites are walked a page at a time when TIDAL sends fewer than asked, with the country and the token in a header")
    func favoritesPaged() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.pageCap = 3 }
        let counted = Locked<[Int]>([])
        let tracks = try await rig.client.favoriteTracks(progress: { count in counted.withLock { $0.append(count) } })
        #expect(tracks.map(\.id.value) == ["99900001", "99900002", "99900004", "99900006"])
        #expect(counted.withLock { $0 } == [3, 4])
        let asked = rig.server.requests("/v1/users/31415926/favorites/tracks")
        #expect(asked.map { $0.query["offset"] } == ["0", "3"])
        #expect(asked.allSatisfy { $0.query["countryCode"] == "NL" && $0.authorization == "Bearer \(rig.credential.accessToken!)" })
        #expect(rig.server.requests.allSatisfy { !$0.query.values.contains(rig.credential.accessToken!) }, "a token never goes in an address")
        #expect(rig.events.withLock { $0 }.contains(.started(.sync)), "background listing goes through the gate behind playback and browsing")
    }

    @Test("A server that answers the same page whatever the offset is not followed for ever")
    func sameEveryPage() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change {
            $0.pageCap = 2
            $0.ignoresOffset = true
        }
        let tracks = try await rig.client.favoriteTracks()
        #expect(tracks.map(\.id.value) == ["99900001", "99900002"])
        #expect(rig.server.requests("/v1/users/31415926/favorites/tracks").count == 2)
    }

    @Test("Playlists: the account's own and hearted ones once each; a playlist's videos are left out and a song twice stays twice")
    func playlists() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let playlists = try await rig.client.playlists()
        #expect(playlists.map(\.uuid) == ["5e6f7a8b-0000-4000-8000-00000000c001", "5e6f7a8b-0000-4000-8000-00000000c002"])
        let items = try await rig.client.playlistTracks(playlists[0].uuid)
        #expect(items.map(\.id.value) == ["99900004", "99900001", "99900004"])
        #expect(playlists[0].streamed(songIDs: items.map(\.id.value)).name == "Evening Quartets")
        #expect(try await rig.client.favoriteAlbums().map(\.id.value) == ["88800001", "88800002"])
        #expect(try await rig.client.favoriteArtists().map(\.name) == ["The Vesper Quartet"])
    }

    @Test("Search finds tracks, albums, artists and playlists; an empty search sends nothing")
    func search() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let found = try await rig.client.search("moon", limit: 20)
        #expect(found.tracks.map(\.id.value) == ["99900001", "99900006"])
        #expect(found.albums.isEmpty)
        let quartet = try await rig.client.search("quartet", limit: 20)
        #expect(quartet.artists.map(\.id.value) == ["7700001"])
        #expect(quartet.playlists.map(\.uuid) == ["5e6f7a8b-0000-4000-8000-00000000c001"])
        let asked = try #require(rig.server.requests("/v1/search").first)
        #expect(asked.query["types"] == "ARTISTS,ALBUMS,TRACKS,PLAYLISTS")
        #expect(rig.events.withLock { $0 }.contains(.started(.browsing)))
        let before = rig.server.requests.count
        #expect(try await rig.client.search("   ", limit: 20) == TidalSearchResult())
        #expect(rig.server.requests.count == before)
    }

    @Test("Album and artist pages: an album and its tracks in order, an artist, their albums and top tracks")
    func pages() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let album = try await rig.client.album("88800002")
        #expect(album.title == "Lamps at Dusk")
        #expect(album.numberOfVolumes == 2)
        #expect(try await rig.client.albumTracks("88800002").map(\.id.value) == ["99900004", "99900005"])
        #expect(try await rig.client.albumTracks("88800001").map(\.id.value) == ["99900001", "99900002", "99900003", "99900007"])
        #expect(try await rig.client.artist("7700001").name == "The Vesper Quartet")
        #expect(try await rig.client.artistAlbums("7700001").map(\.id.value) == ["88800001", "88800003"])
        #expect(try await rig.client.artistTopTracks("7700002").count == 2)
    }

    @Test("Hearts are set and taken off on the account")
    func hearts() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        try await rig.client.setFavorite(true, trackID: "99900005")
        #expect(rig.server.read(\.favoriteTracks).first == "99900005")
        let posted = try #require(rig.server.requests("/v1/users/31415926/favorites/tracks").last)
        #expect(posted.method == "POST" && posted.form["trackIds"] == "99900005")
        try await rig.client.setFavorite(false, trackID: "99900001")
        #expect(!rig.server.read(\.favoriteTracks).contains("99900001"))
    }

    @Test("An id that isn't one of TIDAL's is refused before anything is sent, so it can't reach another path")
    func pathSafety() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        for bad in ["../users", "88800001/../../sessions", "", "12 34", "１２"] {
            await #expect(throws: StreamingError.malformedAnswer) { try await rig.client.album(bad) }
            await #expect(throws: StreamingError.malformedAnswer) { try await rig.client.setFavorite(true, trackID: bad) }
        }
        await #expect(throws: StreamingError.malformedAnswer) { try await rig.client.playlistTracks("5e6f/../x") }
        #expect(throws: StreamingError.malformedAnswer) { try rig.client.imageURL("../../etc") }
        #expect(rig.server.requests.isEmpty)
    }

    @Test("Covers are fetched by UUID at 1280 pixels, without the token")
    func covers() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let url = try rig.client.imageURL("1a2b3c4d-0000-4000-8000-00000000a001")
        #expect(url.path.hasSuffix("/images/1a2b3c4d/0000/4000/8000/00000000a001/1280x1280.jpg"))
        #expect(TidalEndpoints.tidal.images.absoluteString == "https://resources.tidal.com/images")
        let data = try await rig.client.image("1a2b3c4d-0000-4000-8000-00000000a001")
        #expect(String(decoding: data, as: UTF8.self).hasPrefix("JFIF"))
        #expect(rig.server.requests.last?.authorization == nil)
    }

    @Test("A token TIDAL turns down mid-session is refreshed once and the request sent again")
    func turnedDownToken() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.accessTokens.remove(rig.credential.accessToken!) }
        let album = try await rig.client.album("88800001")
        #expect(album.title == "Night Garden")
        #expect(await rig.auth.refreshCount == 1)
        let asked = rig.server.requests("/v1/albums/88800001")
        #expect(asked.count == 2)
        #expect(asked[1].authorization != asked[0].authorization)

        // A refresh TIDAL refuses: signed out, and nothing more is sent.
        rig.server.change {
            $0.accessTokens.removeAll()
            $0.refreshRefusal = (400, "invalid_grant")
        }
        await #expect(throws: StreamingError.signedOut) { try await rig.client.album("88800001") }
        let before = rig.server.requests.count
        await #expect(throws: StreamingError.signedOut) { try await rig.client.album("88800001") }
        #expect(rig.server.requests.count == before)
    }

    @Test("TIDAL's refusals keep its own words, and a 429 closes the gate for everything after it")
    func refusals() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let refusal = await #expect(throws: TidalRefusal.self) { try await rig.client.album("12345") }
        #expect(refusal?.status == 404)
        #expect(refusal?.subStatus == 2001)
        #expect(refusal?.asStreamingError == .server("The requested resource could not be found"))
        #expect(TidalRefusal(status: 401, subStatus: 4005, message: nil).isTokenProblem == false)
        #expect(TidalRefusal(status: 401, subStatus: 11003, message: nil).asStreamingError == .signedOut)

        rig.server.change { $0.mood = .tooMany(retryAfter: 30) }
        await #expect(throws: StreamingError.askedToWait(seconds: 30)) { try await rig.client.album("88800001") }
        #expect(rig.gate.waitingUntil != nil)
        rig.server.change { $0.mood = .fine }
        let before = rig.server.requests.count
        let waited = await #expect(throws: StreamingError.self) { try await rig.client.favoriteTracks() }
        if case .askedToWait = waited {} else { Issue.record("not refused while waiting: \(String(describing: waited))") }
        #expect(rig.server.requests.count == before)
    }
}
