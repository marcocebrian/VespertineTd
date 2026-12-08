//
// Vespertine: TIDAL as a streaming provider, through the streaming core, against the fake TIDAL. Off is off (nothing made,
// no Keychain read, no request); the descriptor's rules (nothing kept, sign-in on TIDAL's terms, a ceiling that starts at
// the client's best); signing in; the collection written beside the files; search and album pages; hearts; covers; songs
// opened at the listener's ceiling; a request to wait closing the gate; and play reports only behind their own switch.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL provider")
struct TidalProviderTests {
    final class Reporter: TidalPlayReporting, @unchecked Sendable {
        let reported = Locked<[String]>([])
        func reportPlayed(trackID: String, at date: Date, credential: TidalCredential) async throws {
            reported.withLock { $0.append(trackID) }
        }
    }

    struct Rig {
        let server: FakeTidal
        let core: StreamingCore
        let database: LibraryDatabase
        let store: MemoryCredentialStore
        let directory: URL
        let reporter: Reporter
    }

    private func rig(credentials: TidalClientCredentials = FakeTidal.credentials) async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: directory.appending(path: "library.sqlite"))
        let store = MemoryCredentialStore()
        let core = StreamingCore(database: database, credentials: store)
        let reporter = Reporter()
        core.register(TidalProvider.descriptor(credentials: credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true, reporter: reporter))
        return Rig(server: server, core: core, database: database, store: store, directory: directory, reporter: reporter)
    }

    private func finish(_ rig: Rig) {
        rig.core.setEnabled([])
        rig.server.stop()
        try? FileManager.default.removeItem(at: rig.directory)
    }

    /// Turns TIDAL on, adds an account and signs it in on TIDAL's page.
    private func signedIn(_ rig: Rig) async throws -> (account: String, provider: TidalProvider) {
        rig.core.setEnabled([Tidal.providerID])
        let account = try rig.core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(rig.core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { Issue.record("not a page sign-in"); throw StreamingError.unsupported }
        let session = try await provider.finishSignIn(challenge, .redirect(rig.server.approve(url)))
        #expect(session == .signedIn(user: "vesper.listener") || session != .signedOut)
        return (account, provider)
    }

    // MARK: The rules

    @Test("Off, TIDAL is never made, sends nothing, and its Keychain item is not read")
    func offIsOff() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        try rig.database.addStreamedSource(provider: Tidal.providerID, account: "earlier", name: Tidal.name)
        try rig.store.save(Data("{}".utf8), provider: Tidal.providerID, account: "earlier")
        rig.core.setEnabled([])
        #expect(rig.core.provider(Tidal.providerID, account: "earlier") == nil)
        #expect(try rig.core.accounts(Tidal.providerID).isEmpty)
        await #expect(throws: StreamingError.off) { try await rig.core.sync(Tidal.providerID, account: "earlier") }
        #expect(rig.core.constructedCount == 0)
        #expect(rig.store.loadCount == 0)
        #expect(rig.server.requests.isEmpty)
    }

    @Test("The descriptor: nothing kept, the engine plays it, sign-in on TIDAL's page (Max) or with a code, Max to start")
    func descriptor() async throws {
        let full = TidalProvider.descriptor(credentials: FakeTidal.credentials)
        #expect(full.storagePolicy == .transientCacheOnly && !full.storagePolicy.allowsKeeping)
        #expect(full.playbackMode == .engine)
        #expect(full.authStyle == .oauth(methods: [.browser, .deviceCode]))
        #expect(full.qualityCeiling == .max)
        #expect(full.capabilities.isSuperset(of: [.search, .library, .playlists, .favorites, .catalog, .playReports]))
        #expect(!full.capabilities.contains(.severalAccounts))
        #expect(full.name == "TIDAL")
        // A client that can only sign in with a code gets Lossless at best.
        let codeOnly = TidalProvider.descriptor(credentials: TidalClientCredentials(deviceCode: FakeTidal.deviceClient))
        #expect(codeOnly.authStyle == .oauth(methods: [.deviceCode]))
        #expect(codeOnly.qualityCeiling == .lossless)
        // Registered: its switch and play reports off, its ceiling at its best.
        let suite = "tidal-provider-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        StreamingCore.registerDefaults(defaults, descriptors: [full])
        #expect(defaults.bool(forKey: StreamingCore.enabledKey("tidal")) == false)
        #expect(defaults.bool(forKey: StreamingCore.playReportsKey("tidal")) == false)
        #expect(StreamingCore.storedQuality(defaults, descriptor: full) == .max)
        // Nothing of a TIDAL song may be kept.
        let rig = try await rig()
        defer { finish(rig) }
        let ref = StreamLocation.Ref(provider: Tidal.providerID, account: "a", id: "99900001")
        var track = try TidalTrack.decodeFixture("99900001").song().track(location: ref.location, sourceID: 1, at: .now)
        track.id = 1
        #expect(!rig.core.mayKeep(track))
        #expect(throws: StreamingError.keepingRefused) { try rig.core.checkKeeping(track) }
    }

    // MARK: Signing in and the collection

    @Test("Signed in on TIDAL's page, the collection is written beside the files: songs once, playlists, hearts, covers")
    func syncCollection() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (account, provider) = try await signedIn(rig)
        #expect(await provider.signInQualityLimit() == nil, "a page sign-in gets Max")
        let summary = try await rig.core.sync(Tidal.providerID, account: account, artwork: ArtworkStore(directory: rig.directory.appending(path: "art")))
        #expect(summary.added == 6, "hearted tracks, the hearted albums' tracks and the playlists' tracks, each once; the withdrawn song left out")
        #expect(summary.playlists == 2)
        // The fake's covers are not real pictures, so the artwork store turns them down; that they were asked for is the point.
        #expect(rig.server.requests.contains { $0.path.hasPrefix("/images/1a2b3c4d/") })
        let tracks = try rig.database.allTracks()
        #expect(tracks.count == 6 && tracks.allSatisfy(\.isStreamed))
        let listing = try await provider.library { _ in }
        #expect(listing.starred == ["99900001", "99900002", "99900004", "99900006"])
        #expect(listing.playlists.first { $0.name == "Evening Quartets" }?.songIDs == ["99900004", "99900001", "99900004"], "in order, a song twice, the video left out")
        // Covers need no token.
        #expect(rig.server.requests.filter { $0.path.hasPrefix("/images/") }.allSatisfy { $0.authorization == nil })
    }

    @Test("Search and album pages read the catalogue without writing to the library; a heart goes to the account")
    func catalogue() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (_, provider) = try await signedIn(rig)
        let found = try await provider.search("moonlit", limit: 10)
        #expect(found.map(\.id).sorted() == ["99900001", "99900006"])
        let album = try await provider.tracks(of: "88800001")
        #expect(album.map(\.id) == ["99900001", "99900002", "99900003"], "in album order, the withdrawn song left out")
        #expect(album.first?.year == 2026)
        #expect(try rig.database.allTracks().isEmpty)
        try await provider.setStarred(true, songID: "99900003")
        #expect(rig.server.read(\.favoriteTracks).first == "99900003")
        try await provider.setStarred(false, songID: "99900003")
        #expect(!rig.server.read(\.favoriteTracks).contains("99900003"))
    }

    // MARK: Playing

    @Test("A song opens at the listener's ceiling: Max as rewrapped DASH FLAC, Lossless as one FLAC file")
    func opensAtCeiling() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (_, provider) = try await signedIn(rig)
        let max = try await Task.detached { try provider.openStream("99900002", ceiling: .max) }.value
        #expect((max as? TidalDASHReader)?.rewraps == true && max.fileExtension == "flac")
        let lossless = try await Task.detached { try provider.openStream("99900002", ceiling: .lossless) }.value
        #expect(lossless is TidalFileReader && lossless.fileExtension == "flac")
        #expect(rig.server.requests("/v1/tracks/99900002/playbackinfopostpaywall").map { $0.query["audioquality"] } == ["HI_RES_LOSSLESS", "LOSSLESS"])
    }

    @Test("When TIDAL asks to wait, the gate closes and songs are refused at once with the wait in words")
    func askedToWait() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (_, provider) = try await signedIn(rig)
        rig.server.change { $0.mood = .tooMany(retryAfter: 60) }
        await #expect(throws: StreamingError.self) { _ = try await provider.search("moonlit", limit: 5) }
        #expect(provider.waitingUntil != nil)
        let before = rig.server.requests.count
        await #expect(throws: StreamingError.self) { _ = try await Task.detached { try provider.openStream("99900002", ceiling: .max) }.value }
        #expect(rig.server.requests.count == before, "nothing sent while the gate is closed")
    }

    @Test("Play reports are sent only while their own switch is on, and turning TIDAL off stops the provider")
    func playReportsAndStop() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (account, provider) = try await signedIn(rig)
        let ref = StreamLocation.Ref(provider: Tidal.providerID, account: account, id: "99900001")
        var track = try TidalTrack.decodeFixture("99900001").song().track(location: ref.location, sourceID: 1, at: .now)
        track.id = 1
        #expect(await rig.core.reportPlayed(track) == false, "off by default")
        #expect(rig.reporter.reported.withLock { $0 }.isEmpty)
        rig.core.playReports = [Tidal.providerID]
        #expect(await rig.core.reportPlayed(track) == true)
        #expect(rig.reporter.reported.withLock { $0 } == ["99900001"])
        // Without a reporter (TIDAL's format unverified), nothing is sent and nothing pretends it was.
        let bare = TidalProvider(account: account, store: rig.store, client: FakeTidal.credentials, endpoints: rig.server.endpoints, allowsLoopbackHTTP: true)
        await #expect(throws: StreamingError.unsupported) { try await bare.reportPlayed(songID: "99900001", at: .now) }

        rig.core.setEnabled([])
        await #expect(throws: StreamingError.off) { _ = try await provider.search("moonlit", limit: 5) }
        #expect(rig.core.provider(Tidal.providerID, account: account) == nil)
    }

    @Test("Signing out deletes the Keychain item; typed sign-in is refused")
    func signOut() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (account, provider) = try await signedIn(rig)
        await #expect(throws: StreamingError.unsupported) {
            _ = try await provider.signIn(ProviderSignIn(server: "x", user: "y", secret: .password("z")))
        }
        await provider.signOut()
        #expect(await provider.session() == .signedOut)
        #expect(rig.store.load(provider: Tidal.providerID, account: account) == nil)
    }
}

extension TidalTrack {
    /// A track of the fictional catalogue.
    static func decodeFixture(_ id: String) throws -> TidalTrack {
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: FakeTidal.fixture("api/catalogue.json"))) as! [String: Any]
        let entry = (catalogue["tracks"] as! [[String: Any]]).first { "\($0["id"]!)" == id }!
        return try JSONDecoder().decode(TidalTrack.self, from: JSONSerialization.data(withJSONObject: entry))
    }
}
