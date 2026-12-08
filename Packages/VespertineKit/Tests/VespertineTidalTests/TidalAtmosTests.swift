//
// Vespertine: Dolby Atmos from TIDAL, against the fake TIDAL. TIDAL sends its Atmos mixes only as protected HLS (FairPlay)
// from its public API's track manifests, as its own players ask for them. Vespertine asks only for songs that have a mix, only
// while the listener's Atmos switch is on, takes only FairPlay, and gets the licence from TIDAL for macOS's player. Anything
// else plays the stereo version, and the signal path says why.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL Dolby Atmos")
struct TidalAtmosTests {
    struct Rig {
        let server: FakeTidal
        let core: StreamingCore
        let account: String
        let provider: TidalProvider
        let directory: URL
    }

    /// TIDAL on and signed in on its page. `sync`: the collection is listed first (so the provider knows which songs have a mix).
    private func rig(sync: Bool = true) async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-atmos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: directory.appending(path: "library.sqlite"))
        let core = StreamingCore(database: database, credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        let account = try core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))
        if sync { _ = try await core.sync(Tidal.providerID, account: account) }
        return Rig(server: server, core: core, account: account, provider: provider, directory: directory)
    }

    private func finish(_ rig: Rig) {
        rig.core.setEnabled([])
        rig.server.stop()
        try? FileManager.default.removeItem(at: rig.directory)
    }

    private func ref(_ rig: Rig, _ id: String) -> StreamLocation.Ref {
        StreamLocation.Ref(provider: Tidal.providerID, account: rig.account, id: id)
    }

    /// Asks the core, as the engine does before opening a song, whether macOS's player plays it from a protected stream.
    private func protected(_ rig: Rig, _ id: String) async throws -> (any ProtectedStream)? {
        let core = rig.core, ref = ref(rig, id)
        return try await Task.detached { try core.openProtected(ref) }.value
    }

    /// Opens the song's ordinary stream through the core, as the playback cache does, and answers what the core found.
    private func stereo(_ rig: Rig, _ id: String) async throws -> StreamDelivery {
        let core = rig.core, ref = ref(rig, id)
        _ = try await Task.detached { try core.open(ref) }.value
        return try #require(StreamFindings.finding(cacheKey: ref.cacheKey)?.delivery)
    }

    private func manifestRequests(_ rig: Rig) -> [FakeTidal.Request] {
        rig.server.requests.filter { $0.path.hasPrefix("/v2/trackManifests/") }
    }

    // MARK: Asking for it

    @Test("TIDAL is the provider that plays Atmos through macOS, and the listener's Atmos switch starts on")
    func switchStartsOn() async throws {
        let rig = try await rig(sync: false)
        defer { finish(rig) }
        #expect(TidalProvider.supported.contains(.immersive))
        #expect(rig.core.immersive(Tidal.providerID))
        rig.core.setImmersive(false, for: Tidal.providerID)
        #expect(!rig.core.immersive(Tidal.providerID))
        let defaults = try #require(UserDefaults(suiteName: "tidal-atmos-\(UUID().uuidString)"))
        StreamingCore.registerDefaults(defaults, descriptors: [TidalProvider.descriptor(credentials: FakeTidal.credentials)])
        #expect(defaults.bool(forKey: StreamingCore.immersiveKey(Tidal.providerID)))
    }

    @Test("A song with a Dolby Atmos mix is asked for as FairPlay HLS of E-AC-3 JOC from the track manifests, with the token")
    func asksTrackManifests() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let stream = try #require(try await protected(rig, "99900002"))
        let asked = try #require(manifestRequests(rig).last)
        #expect(asked.path == "/v2/trackManifests/99900002")
        #expect(asked.query["formats"] == "EAC3_JOC" && asked.query["manifestType"] == "HLS" && asked.query["uriScheme"] == "HTTPS")
        #expect(asked.query["usage"] == "PLAYBACK" && asked.query["adaptive"] == "false")
        #expect(asked.authorization?.hasPrefix("Bearer access-") == true)
        #expect(stream.playlist.absoluteString.hasPrefix("http://127.0.0.1:\(rig.server.port)/hls/99900002/master.m3u8"))
        #expect(stream.rendering.format == DolbyAtmos.codecName && stream.rendering.protected)
        // The signal path's row: what TIDAL sent, and who plays it.
        let delivery = try #require((stream as? any DeliveredStream)?.delivery)
        #expect(delivery.isAtmos && delivery.protected && delivery.codec == "E-AC-3 JOC" && delivery.sampleRate == 48_000)
        #expect(delivery.summary == "Dolby Atmos (48 kHz, E-AC-3 JOC)")
        #expect(delivery.note == "Protected stream (FairPlay): macOS plays it, and Vespertine never sees the samples.")
        #expect(StreamFindings.finding(cacheKey: ref(rig, "99900002").cacheKey)?.delivery == delivery)
    }

    @Test("A stereo song is never asked for in Atmos: no request, and it opens as bytes as before")
    func stereoSongNotAsked() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        #expect(try await protected(rig, "99900001") == nil)
        #expect(manifestRequests(rig).isEmpty)
        let delivery = try await stereo(rig, "99900001")
        #expect(!delivery.isAtmos && delivery.atmosMix == nil && delivery.note == nil)
    }

    @Test("A song the provider hasn't listed yet is looked up once to learn whether it has a mix")
    func unlistedSongLookedUp() async throws {
        let rig = try await rig(sync: false)
        defer { finish(rig) }
        #expect(try await protected(rig, "99900002") != nil)
        #expect(rig.server.requests("/v1/tracks/99900002").count == 1)
        _ = try await protected(rig, "99900002")
        #expect(rig.server.requests("/v1/tracks/99900002").count == 1)
        #expect(try await protected(rig, "99900003") == nil)
        #expect(rig.server.requests("/v1/tracks/99900003").count == 1)
        #expect(manifestRequests(rig).map(\.path) == ["/v2/trackManifests/99900002", "/v2/trackManifests/99900002"])
    }

    // MARK: The stereo version, and why

    @Test("Atmos switched off: nothing is asked, and the stereo version says the song has a mix that is off here")
    func switchedOff() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        rig.core.setImmersive(false, for: Tidal.providerID)
        #expect(try await protected(rig, "99900002") == nil)
        #expect(manifestRequests(rig).isEmpty)
        let delivery = try await stereo(rig, "99900002")
        #expect(delivery.atmosMix == .off && !delivery.isAtmos)
        #expect(delivery.note == "This song has a Dolby Atmos mix on TIDAL. It plays in stereo here because Dolby Atmos is off in Settings.")
    }

    @Test("Only FairPlay is taken: a Widevine answer, an unprotected one or a refusal plays the stereo version, said so")
    func onlyFairPlay() async throws {
        for answer in [FakeTidal.AtmosManifest.widevine, .unprotected, .refuse(status: 403, code: "CLIENT_NOT_ENTITLED"), .stereoOnly] {
            let rig = try await rig()
            defer { finish(rig) }
            rig.server.change { $0.atmosManifests["99900002"] = answer }
            #expect(try await protected(rig, "99900002") == nil, "\(answer)")
            let delivery = try await stereo(rig, "99900002")
            #expect(delivery.atmosMix == .notSent, "\(answer)")
            #expect(delivery.note == "TIDAL didn’t send its Dolby Atmos mix, so the stereo version played.")
        }
    }

    @Test("macOS couldn't play the mix: the stereo version plays, and says so")
    func couldNotPlay() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let stream = try #require(try await protected(rig, "99900002"))
        stream.couldNotPlay(StreamingError.status(403))
        let delivery = try await stereo(rig, "99900002")
        #expect(delivery.atmosMix == .couldNotPlay)
        #expect(delivery.note == "TIDAL’s Dolby Atmos mix couldn’t play here, so the stereo version played.")
    }

    @Test("On a speaker group macOS can't render Atmos: the song's stereo version says so, with no request to TIDAL (seen live: Bar 118 + ZD3 + K11)")
    func speakerGroup() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let core = rig.core, songRef = ref(rig, "99900002")
        core.declineProtected(songRef, because: .speakerGroup)
        #expect(manifestRequests(rig).isEmpty)
        let delivery = try await stereo(rig, "99900002")
        #expect(delivery.atmosMix == .speakerGroup && !delivery.isAtmos)
        #expect(delivery.note == "This song has a Dolby Atmos mix on TIDAL. It plays in stereo here because macOS renders Dolby Atmos to one output, and this is a speaker group.")
        // The next play on a single output asks for the mix again, and the reason is gone.
        #expect(try await protected(rig, "99900002") != nil)
        #expect(try await stereo(rig, "99900002").atmosMix == nil)
    }

    @Test("A song's stereo stream opened ahead of the decision (the next song, staged) is told too")
    func speakerGroupAfterStagedOpen() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let staged = try await stereo(rig, "99900002")
        #expect(staged.atmosMix == nil)
        rig.core.declineProtected(ref(rig, "99900002"), because: .speakerGroup)
        let finding = try #require(StreamFindings.finding(cacheKey: ref(rig, "99900002").cacheKey)?.delivery)
        #expect(finding.atmosMix == .speakerGroup && finding.note?.hasSuffix("this is a speaker group.") == true)
    }

    @Test("A speaker group says nothing of a stereo song, or of a song not yet known to have a mix; Atmos off stays the reason when it is off")
    func speakerGroupOnlyWhereItMatters() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let core = rig.core
        core.declineProtected(ref(rig, "99900001"), because: .speakerGroup)
        #expect(try await stereo(rig, "99900001").atmosMix == nil)
        core.setImmersive(false, for: Tidal.providerID)
        #expect(try await protected(rig, "99900002") == nil)
        core.declineProtected(ref(rig, "99900002"), because: .speakerGroup)
        #expect(try await stereo(rig, "99900002").atmosMix == .off)
    }

    // MARK: Albums

    @Test("TIDAL's Atmos-only albums are read as such from what TIDAL lists")
    func atmosOnlyRead() throws {
        let json = #"{"id": 247844429, "title": "Fossora (Dolby Atmos)", "audioQuality": "LOW", "audioModes": ["DOLBY_ATMOS"], "mediaMetadata": {"tags": ["DOLBY_ATMOS"]}}"#
        let album = try JSONDecoder().decode(TidalAlbum.self, from: Data(json.utf8)).catalogue
        #expect(album.hasAtmos && album.atmosOnly)
        let mixed = #"{"id": 2, "title": "Demo", "audioQuality": "LOSSLESS", "audioModes": ["STEREO", "DOLBY_ATMOS"], "mediaMetadata": {"tags": ["LOSSLESS", "HIRES_LOSSLESS", "DOLBY_ATMOS"]}}"#
        let both = try JSONDecoder().decode(TidalAlbum.self, from: Data(mixed.utf8)).catalogue
        #expect(both.hasAtmos && !both.atmosOnly && both.quality == .max)
    }

    @Test("A track that is only an Atmos mix is kept as E-AC-3, not as TIDAL's lossy tier; a track with stereo too is not")
    func atmosOnlyTrack() throws {
        let only = #"{"id": 247844430, "title": "Atopos", "audioQuality": "LOW", "audioModes": ["DOLBY_ATMOS"], "mediaMetadata": {"tags": ["DOLBY_ATMOS"]}}"#
        let song = try JSONDecoder().decode(TidalTrack.self, from: Data(only.utf8)).song()
        #expect(song.mediaType == "audio/eac3" && song.suffix == "m4a")
        let both = #"{"id": 99, "title": "Demo", "audioQuality": "LOSSLESS", "audioModes": ["STEREO", "DOLBY_ATMOS"], "mediaMetadata": {"tags": ["LOSSLESS", "HIRES_LOSSLESS", "DOLBY_ATMOS"]}}"#
        #expect(try JSONDecoder().decode(TidalTrack.self, from: Data(both.utf8)).song().mediaType == "audio/flac")
    }

    @Test("While the mix plays, a stereo open of the same song (a prefetch) doesn't replace what the signal path says TIDAL sent (seen live)")
    func protectedFindingKept() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let stream = try #require(try await protected(rig, "99900002"))
        let key = ref(rig, "99900002").cacheKey
        let core = rig.core, songRef = ref(rig, "99900002")
        _ = try await Task.detached { try core.open(songRef) }.value
        #expect(StreamFindings.finding(cacheKey: key)?.delivery?.protected == true)
        // Once macOS couldn't play it, the stereo version's own row (and why) is what the path says.
        stream.couldNotPlay(StreamingError.status(403))
        let delivery = try await stereo(rig, "99900002")
        #expect(!delivery.protected && delivery.atmosMix == .couldNotPlay)
        // Asked again with Atmos off: the protected row is gone too.
        _ = try await protected(rig, "99900002")
        rig.core.setImmersive(false, for: Tidal.providerID)
        #expect(try await protected(rig, "99900002") == nil)
        #expect(try await stereo(rig, "99900002").atmosMix == .off)
    }

    // MARK: The licence

    @Test("The FairPlay certificate is fetched without the token; the licence is asked for with it, as TIDAL's own player does")
    func licence() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let stream = try #require(try await protected(rig, "99900002"))
        let certificate = try await stream.certificate()
        #expect(certificate == FakeTidal.fairPlayCertificate)
        let spc = Data("server playback context".utf8)
        let ckc = try await stream.contentKey(for: spc)
        #expect(ckc == FakeTidal.contentKey(for: spc))
        let cert = try #require(rig.server.requests("/fp/certificate").last)
        #expect(cert.method == "GET" && cert.authorization == nil)
        let asked = try #require(rig.server.requests("/fp/license").last)
        #expect(asked.method == "POST" && asked.authorization?.hasPrefix("Bearer access-") == true)
        #expect(asked.headers["content-type"] == "application/octet-stream")
        #expect(UUID(uuidString: asked.headers["x-tidal-streaming-session-id"] ?? "") != nil)
        #expect(asked.body == spc)
    }

    @Test("A licence TIDAL refuses is an error, and a licence or certificate address that isn't TIDAL's https is never asked")
    func licenceRefusedAndAddresses() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        rig.server.change { $0.licenceStatus = 403 }
        let stream = try #require(try await protected(rig, "99900002"))
        await #expect(throws: (any Error).self) { _ = try await stream.contentKey(for: Data("spc".utf8)) }
        #expect(!TidalAtmos.acceptable(URL(string: "http://fp.fa.tidal.com/license")!, allowsLoopbackHTTP: false))
        #expect(!TidalAtmos.acceptable(URL(string: "https://example.com/license")!, allowsLoopbackHTTP: false))
        #expect(TidalAtmos.acceptable(URL(string: "https://fp.fa.tidal.com/license")!, allowsLoopbackHTTP: false))
        #expect(TidalAtmos.acceptable(URL(string: "https://sp-ad-cf.audio.tidal.com/x.m3u8")!, allowsLoopbackHTTP: false))
    }
}
