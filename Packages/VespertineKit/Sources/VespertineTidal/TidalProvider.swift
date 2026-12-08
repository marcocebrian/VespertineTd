//
// Vespertine: TIDAL (unofficial, beta) as a streaming provider. It reads the listener's own TIDAL account: the collection
// (hearted tracks and albums, own and hearted playlists) written beside the files, search and album pages from the whole
// catalogue, hearts, covers, and each song opened as bytes for Vespertine's own engine at the listener's quality ceiling.
// Nothing is kept beyond the transient playback cache. Telling TIDAL what was played is a separate switch, off unless the
// listener turns it on. Not made or approved by TIDAL.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineLibrary
import VespertineStreaming

/// Tells TIDAL that a song was played, for the artist's payout. Only used while the listener's play-report switch is on.
public protocol TidalPlayReporting: Sendable {
    func reportPlayed(trackID: String, at date: Date, credential: TidalCredential) async throws
}

public final class TidalProvider: StreamingProvider, ProtectedStreamProviding, @unchecked Sendable {
    /// What the provider can do. `.playReports` is the listener's separate switch, off by default; `.immersive` (Dolby Atmos
    /// through macOS's own player) is the listener's switch too, on by default.
    public static let supported: ProviderCapabilities = [.search, .library, .playlists, .favorites, .catalog, .playReports, .rangeRequests, .immersive]

    /// What the streaming core is told of TIDAL with these client credentials: sign-in on TIDAL's own page (Max) when the
    /// client allows it, else with a code (Lossless); a ceiling that starts at the best the client can get; nothing kept.
    public static func descriptor(credentials: TidalClientCredentials, endpoints: TidalEndpoints = .tidal, allowsLoopbackHTTP: Bool = false,
                                  timeout: TimeInterval = 20, reporter: (any TidalPlayReporting)? = nil) -> ProviderDescriptor {
        ProviderDescriptor(id: Tidal.providerID, name: Tidal.name, capabilities: supported, playbackMode: .engine,
                           storagePolicy: .transientCacheOnly, authStyle: .oauth(methods: credentials.methods),
                           qualityCeiling: credentials.bestQuality,
                           make: { account, store in
                               TidalProvider(account: account, store: store, client: credentials, endpoints: endpoints,
                                             allowsLoopbackHTTP: allowsLoopbackHTTP, timeout: timeout, reporter: reporter)
                           })
    }

    public let id = Tidal.providerID
    public let account: String
    public let capabilities = TidalProvider.supported
    public let playbackMode = ProviderPlaybackMode.engine
    public let storagePolicy = ProviderStoragePolicy.transientCacheOnly

    let auth: TidalAuth
    let client: TidalClient
    let resolver: TidalStreamResolver
    private let gate: RequestGate
    private let session: URLSession
    private let timeout: TimeInterval
    private let allowsLoopbackHTTP: Bool
    private let reporter: (any TidalPlayReporting)?
    private let stopped = Locked(false)

    /// What the provider knows of songs' Dolby Atmos mixes, in memory: whether a song has one (from every list of songs it read),
    /// and why a song's mix didn't play, for its stereo version's signal path.
    private struct AtmosBook {
        var hasMix: [String: Bool] = [:]
        var stereoBecause: [String: StreamDelivery.AtmosMix] = [:]
    }
    private let atmos = Locked(AtmosBook())

    public init(account: String, store: any CredentialStore, client credentials: TidalClientCredentials, endpoints: TidalEndpoints = .tidal,
                allowsLoopbackHTTP: Bool = false, timeout: TimeInterval = 20, gate: RequestGate = RequestGate(),
                reporter: (any TidalPlayReporting)? = nil) {
        self.account = account
        self.gate = gate
        self.timeout = timeout
        self.allowsLoopbackHTTP = allowsLoopbackHTTP
        self.reporter = reporter
        session = TidalHTTP.makeSession(timeout: timeout)
        let http = TidalHTTP(session: session, gate: gate)
        auth = TidalAuth(account: account, store: store, client: credentials, endpoints: endpoints, http: http)
        client = TidalClient(auth: auth, http: http, endpoints: endpoints)
        resolver = TidalStreamResolver(client: client, allowsLoopbackHTTP: allowsLoopbackHTTP)
    }

    deinit { session.invalidateAndCancel() }

    public var waitingUntil: Date? { gate.waitingUntil }

    public func stop() {
        stopped.withLock { $0 = true }
        session.invalidateAndCancel()
    }

    func running() throws {
        if stopped.withLock({ $0 }) { throw StreamingError.off }
    }

    // MARK: Signing in

    public func session() async -> ProviderSession { await auth.session() }

    /// TIDAL is signed in to on its own page or with a code, never with typed fields.
    public func signIn(_ request: ProviderSignIn) async throws -> ProviderSession { throw StreamingError.unsupported }

    public func beginSignIn(_ method: SignInMethod) async throws -> SignInChallenge {
        try running()
        return try await auth.begin(method)
    }

    public func finishSignIn(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> ProviderSession {
        try running()
        let credential = try await auth.finish(challenge, answer)
        return .signedIn(user: credential.userName ?? "")
    }

    public func signInQualityLimit() async -> StreamQuality? { await auth.stored()?.qualityLimit }

    public func signOut() async { await auth.signOut() }

    /// The name the account goes by, for the account row. TIDAL has no server address.
    public func rememberedSignIn() async -> (server: String, user: String)? {
        await auth.stored()?.userName.map { (server: Tidal.name, user: $0) }
    }

    // MARK: The library

    public func search(_ text: String, limit: Int) async throws -> [StreamedSong] {
        try running()
        return try await noted(client.search(text, limit: limit).tracks).filter(\.isStreamable).map { $0.song() }
    }

    public func tracks(of albumID: String) async throws -> [StreamedSong] {
        try running()
        async let album = client.album(albumID)
        async let tracks = client.albumTracks(albumID)
        let full = try? await album
        return try await noted(tracks).filter(\.isStreamable).map { $0.song(album: full) }
    }

    /// The account's collection: hearted tracks, the tracks of hearted albums, and the tracks of its own and hearted
    /// playlists. Each song once; the hearted ones starred.
    public func library(progress: @escaping @Sendable (Int) -> Void) async throws -> ProviderLibrary {
        try running()
        var songs: [StreamedSong] = []
        var seen = Set<String>()
        func add(_ track: TidalTrack, album: TidalAlbum? = nil, starred: Bool = false) {
            _ = noted([track])
            guard track.isStreamable, seen.insert(track.id.value).inserted else { return }
            songs.append(track.song(album: album, starred: starred))
        }
        let hearted = try await client.favoriteTracks(progress: progress)
        let starred = Set(hearted.map(\.id.value))
        for track in hearted { add(track, starred: true) }
        for album in try await client.favoriteAlbums() {
            try Task.checkCancellation()
            try running()
            for track in try await client.albumTracks(album.id.value, .sync) { add(track, album: album, starred: starred.contains(track.id.value)) }
            progress(songs.count)
        }
        var playlists: [StreamedPlaylist] = []
        for playlist in try await client.playlists() {
            try Task.checkCancellation()
            try running()
            let tracks = try await client.playlistTracks(playlist.uuid).filter(\.isStreamable)
            for track in tracks { add(track, starred: starred.contains(track.id.value)) }
            playlists.append(playlist.streamed(songIDs: tracks.map(\.id.value)))
            progress(songs.count)
        }
        return ProviderLibrary(songs: songs, playlists: playlists, starred: starred)
    }

    public func setStarred(_ starred: Bool, songID: String) async throws {
        try running()
        try await client.setFavorite(starred, trackID: songID)
    }

    /// Hearts or un-hearts an album on the account ("Add to My Collection" on an album page).
    public func setStarred(_ starred: Bool, albumID: String) async throws {
        try running()
        try await client.setFavorite(starred, albumID: albumID)
    }

    public func reportPlayed(songID: String, at date: Date) async throws {
        try running()
        // TIDAL's play-event format is not public and has not been checked against a real account yet, so nothing is
        // sent until a reporter for it exists (PLAN step 19).
        guard let reporter, let credential = await auth.stored(), credential.canSignIn else { throw StreamingError.unsupported }
        try await reporter.reportPlayed(trackID: songID, at: date, credential: try await auth.current(.sync))
    }

    public func artwork(_ coverArt: String) async throws -> Data {
        try running()
        return try await client.image(coverArt)
    }

    // MARK: Dolby Atmos

    /// Notes which of `tracks` have a Dolby Atmos mix, and answers them as they were.
    func noted(_ tracks: [TidalTrack]) -> [TidalTrack] {
        atmos.withLock { book in
            for track in tracks { book.hasMix[track.id.value] = track.hasAtmos }
            if book.hasMix.count > 20_000 { book.hasMix.removeAll() }
        }
        return tracks
    }

    /// Whether the song has a Dolby Atmos mix: from the lists already read, else from TIDAL once.
    private func hasMix(_ songID: String) throws -> Bool {
        if let known = atmos.withLock({ $0.hasMix[songID] }) { return known }
        let client = client
        let track = try TidalBlocking.wait { try await client.track(songID, .playback) }
        return noted([track]).first?.hasAtmos == true
    }

    /// The song's Dolby Atmos mix as TIDAL sends it, protected HLS under FairPlay, for macOS's own player; nil for a song with
    /// no mix (nothing is asked), while the listener's switch is off, or when TIDAL sends anything else. Blocks.
    public func openProtectedStream(_ songID: String, allowed: Bool) throws -> (any ProtectedStream)? {
        try running()
        guard TidalID.isNumeric(songID), try hasMix(songID) else { return nil }
        guard allowed else {
            atmos.withLock { $0.stereoBecause[songID] = .off }
            return nil
        }
        try gate.throwIfWaiting()
        let client = client, loopback = allowsLoopbackHTTP
        let answer = try TidalBlocking.wait { try await TidalAtmos.ask(songID, client: client, allowsLoopbackHTTP: loopback) }
        guard case .fairPlay(let playlist, let certificate, let licence) = answer else {
            atmos.withLock { $0.stereoBecause[songID] = .notSent }
            return nil
        }
        atmos.withLock { $0.stereoBecause[songID] = nil }
        return TidalProtectedStream(trackID: songID, playlist: playlist, certificate: certificate, licence: licence, client: client, ceiling: .max) {
            [atmos] id, _ in atmos.withLock { $0.stereoBecause[id] = .couldNotPlay }
        }
    }

    /// The output is a speaker group: the stereo version plays, and says why, for a song known to have a mix.
    @discardableResult
    public func ordinaryStreamPlays(_ songID: String, because reason: ProtectedStreamRefusal) -> Bool {
        guard reason == .speakerGroup else { return false }
        return atmos.withLock { book in
            guard book.hasMix[songID] == true else { return false }
            book.stereoBecause[songID] = .speakerGroup
            return true
        }
    }

    // MARK: Playing

    public func openStream(_ songID: String) throws -> any RemoteCacheReader { try openStream(songID, ceiling: nil) }

    /// Asks TIDAL how to play the song at `ceiling` (within what the sign-in allows), then opens what it sent. Blocks.
    public func openStream(_ songID: String, ceiling: StreamQuality?) throws -> any RemoteCacheReader {
        try running()
        try gate.throwIfWaiting()
        let resolver = resolver
        let auth = auth
        var stream = try TidalBlocking.wait {
            let limit = await auth.stored()?.qualityLimit
            return try await resolver.resolve(songID, ceiling: ceiling ?? .max, limit: limit)
        }
        stream.atmosMix = atmos.withLock { $0.stereoBecause[songID] }
        let tier = stream.tier
        let cdn = TidalCDN(timeout: timeout, allowsLoopbackHTTP: allowsLoopbackHTTP)
        return try TidalReader.open(stream, cdn: cdn, policy: allowsLoopbackHTTP ? .listenersOwn : .fromTheNetwork) {
            try TidalBlocking.wait { try await resolver.resolve(songID, exactly: tier) }
        }
    }
}
