//
// Vespertine: music servers in the app. One switch per provider, off by default (`streaming.<id>.enabled`). Off, the
// provider is never made, nothing is sent, its Keychain item is not read, and its songs are in no list. The rules are the
// streaming core's (docs/STREAMING.md); this is what Settings and the library talk to.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Observation
import VespertineLibrary
import VespertineOpenSubsonic
import VespertineStreaming
import VespertineTidal

@Observable
@MainActor
final class StreamingModel {
    /// Every provider switch the app has, registered off. TIDAL's is here even in a build that can't sign in to it, so a
    /// switch turned on before stays a stored choice and nothing else.
    nonisolated static let ids: [String] = [OpenSubsonicProvider.providerID, Tidal.providerID]

    /// The providers this build can make: OpenSubsonic always, TIDAL (unofficial, beta) only when a client to sign in with
    /// is there, the listener's own file or the release build's. Without one it is not available in this build: never
    /// registered, so never made.
    nonisolated static func descriptors(tidal: TidalConfig.Availability) -> [ProviderDescriptor] {
        var descriptors = [OpenSubsonicProvider.descriptor]
        if let credentials = tidal.credentials { descriptors.append(TidalProvider.descriptor(credentials: credentials)) }
        return descriptors
    }

    /// Where TIDAL's client comes from on this Mac. Reads two local files at most; sends nothing.
    nonisolated static func tidalAvailability() -> TidalConfig.Availability {
        TidalConfig.availability(bundled: TidalConfig.bundledFile(in: .main), listener: TidalConfig.defaultListenerFile())
    }

    /// Registers every switch and play report off, and each quality ceiling at its provider's best (TIDAL: Max).
    nonisolated static func registerDefaults(_ defaults: UserDefaults) {
        StreamingCore.registerDefaults(defaults, providers: ids)
        defaults.register(defaults: [StreamingCore.qualityKey(Tidal.providerID): StreamQuality.max.rawValue,
                                     StreamingCore.immersiveKey(Tidal.providerID): true])
    }

    /// The providers whose switch is on, as stored. Read before the library is, so that the first list drawn already
    /// leaves out those that are off.
    nonisolated static func enabled(in defaults: UserDefaults) -> Set<String> {
        Set(ids.filter { defaults.bool(forKey: StreamingCore.enabledKey($0)) })
    }

    /// What is known of one account while its provider is on.
    struct AccountState: Equatable {
        var session: ProviderSession?
        var server: String?
        var syncing = false
        /// Songs listed so far in the sync that is running.
        var listed = 0
        var problem: String?
        var lastSync: StreamSyncSummary?
        /// The best the account's sign-in lets the service send, when less than the provider's (TIDAL with a code: Lossless).
        var limit: StreamQuality?
    }

    let core: StreamingCore
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var player: PlayerController?

    private(set) var enabled: Set<String>
    private(set) var reporting: Set<String>
    /// By the account's source path.
    private(set) var states: [String: AccountState] = [:]
    /// Where TIDAL's client comes from, or that this build has none.
    private(set) var tidal: TidalConfig.Availability
    @ObservationIgnored private let tidalFile: URL
    /// The build's own client file (a release build's git-ignored resource), if it has one.
    @ObservationIgnored private let tidalBundled: URL?
    @ObservationIgnored private var makeTidal: (TidalClientCredentials) -> ProviderDescriptor
    @ObservationIgnored private let credentials: any CredentialStore

    /// `tidal`, `tidalFile`, `tidalBundled`, `makeTidal`: where TIDAL's client comes from and how its provider is made (tests pass
    /// their own).
    init(library: LibraryStore, defaults: UserDefaults, player: PlayerController?, credentials: any CredentialStore = KeychainCredentialStore(),
         descriptors: [ProviderDescriptor]? = nil, tidal: TidalConfig.Availability? = nil, tidalFile: URL = TidalConfig.defaultListenerFile(),
         tidalBundled: URL? = TidalConfig.bundledFile(in: .main),
         makeTidal: @escaping (TidalClientCredentials) -> ProviderDescriptor = { TidalProvider.descriptor(credentials: $0) }) {
        self.library = library
        self.defaults = defaults
        self.player = player
        self.tidalFile = tidalFile
        self.tidalBundled = tidalBundled
        self.makeTidal = makeTidal
        self.credentials = credentials
        let tidal = tidal ?? (descriptors == nil ? Self.tidalAvailability() : .notAvailable)
        self.tidal = tidal
        core = StreamingCore(database: library.database, credentials: credentials)
        var all = descriptors ?? [OpenSubsonicProvider.descriptor]
        if let client = tidal.credentials, !all.contains(where: { $0.id == Tidal.providerID }) { all.append(makeTidal(client)) }
        for descriptor in all { core.register(descriptor) }
        for descriptor in all {
            if let quality = StreamingCore.storedQuality(defaults, descriptor: descriptor) { core.setQualityCeiling(quality, for: descriptor.id) }
            Self.applyImmersive(descriptor, core: core, defaults: defaults)
        }
        let ids = all.map(\.id)
        enabled = Set(ids.filter { defaults.bool(forKey: StreamingCore.enabledKey($0)) })
        reporting = Set(ids.filter { defaults.bool(forKey: StreamingCore.playReportsKey($0)) })
        core.setEnabled(enabled)
        core.playReports = reporting.intersection(enabled)
        for id in enabled { refresh(id) }
    }

    var anyOn: Bool { !enabled.isEmpty }
    func isOn(_ id: String) -> Bool { enabled.contains(id) }

    /// Whether this build can make the provider (TIDAL needs a client to sign in with).
    /// Reads `tidal` too, so a view that asks draws again when a client file is added or removed.
    func isAvailable(_ id: String) -> Bool {
        _ = tidal
        return core.descriptor(id) != nil
    }

    func descriptor(_ id: String) -> ProviderDescriptor? { core.descriptor(id) }

    // MARK: Quality

    /// The most the provider may send: the listener's choice, its best until lowered. Nil for one with nothing to choose.
    func quality(_ id: String) -> StreamQuality? { core.qualityCeiling(id) }

    /// Sets the most the provider may send, from the next song on, and keeps the choice.
    func setQuality(_ quality: StreamQuality, _ id: String) {
        guard let best = core.descriptor(id)?.qualityCeiling else { return }
        let kept = min(quality, best)
        defaults.set(kept.rawValue, forKey: StreamingCore.qualityKey(id))
        core.setQualityCeiling(kept, for: id)
        qualityVersion += 1
    }

    /// Bumped when a ceiling changes, so views that read it through `quality(_:)` draw again.
    private(set) var qualityVersion = 0

    // MARK: Dolby Atmos

    /// Whether the provider plays songs' Dolby Atmos mixes through macOS's own player when its service has them (on until the
    /// listener turns it off). False for a provider that can't.
    func immersive(_ id: String) -> Bool {
        _ = immersiveVersion
        return core.immersive(id)
    }

    /// Sets the listener's Dolby Atmos switch, from the next song on, and keeps the choice.
    func setImmersive(_ on: Bool, _ id: String) {
        guard core.descriptor(id)?.capabilities.contains(.immersive) == true else { return }
        defaults.set(on, forKey: StreamingCore.immersiveKey(id))
        core.setImmersive(on, for: id)
        immersiveVersion += 1
    }

    /// Bumped when the Atmos switch changes, so views that read it draw again.
    private(set) var immersiveVersion = 0

    private static func applyImmersive(_ descriptor: ProviderDescriptor, core: StreamingCore, defaults: UserDefaults) {
        guard descriptor.capabilities.contains(.immersive) else { return }
        let key = StreamingCore.immersiveKey(descriptor.id)
        core.setImmersive(defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key), for: descriptor.id)
    }

    // MARK: QA

    /// QA only: the wait TIDAL "asked for", for a snapshot of that state.
    @ObservationIgnored private var previewWaiting: Date?

    /// QA only (`-VespertineTidalPreview`, on a test library with an in-memory credential store): draws TIDAL's Settings
    /// section in a given state. A made-up client is used when the build has none; nothing is sent to TIDAL.
    func previewTidalForQA(_ state: String) async {
        let demo = TidalClientCredentials.Client(id: "qa-preview")
        let client = state == "codeOnly" ? TidalClientCredentials(deviceCode: demo) : TidalClientCredentials(deviceCode: demo, pkce: demo)
        if state == "unavailable" {
            useTidal(.notAvailable)
            return
        }
        useTidal(.available(client, origin: state == "own" ? .listener : .bundled))
        guard state != "off" else { return }
        setOn(true, Tidal.providerID)
        guard ["signedIn", "code", "waiting", "failed", "own", "syncing"].contains(state),
              let account = try? core.addAccount(Tidal.providerID, name: Tidal.name) else { return }
        // After the account's own look at the Keychain (which finds nothing in memory) has finished.
        try? await Task.sleep(for: .seconds(1))
        let path = StreamLocation.sourcePath(provider: Tidal.providerID, account: account)
        var shown = AccountState(session: .signedIn(user: "vesper.listener"))
        switch state {
        case "code": shown.limit = .lossless
        case "waiting": previewWaiting = Date().addingTimeInterval(60)
        case "failed": shown.session = .signedOut
        case "syncing": shown.syncing = true; shown.listed = 412
        default: break
        }
        states[path] = shown
    }

    /// QA only (`-VespertineTidalDemo`, on a test library with an in-memory credential store): signs in to the fake TIDAL at
    /// `server` with a made-up client and lists its fictional collection. Nothing is sent to TIDAL.
    func startTidalDemoForQA(_ server: TidalDemoServer) async {
        let endpoints = TidalEndpoints.local(server.base)
        makeTidal = { TidalProvider.descriptor(credentials: $0, endpoints: endpoints, allowsLoopbackHTTP: true) }
        useTidal(.available(TidalDemoServer.credentials, origin: .bundled))
        setOn(true, Tidal.providerID)
        guard let account = try? accounts(Tidal.providerID).first?.streamedAccount?.account ?? core.addAccount(Tidal.providerID, name: Tidal.name),
              let data = try? JSONEncoder().encode(TidalDemoServer.credential) else { return }
        try? credentials.save(data, provider: Tidal.providerID, account: account)
        signedIn(Tidal.providerID, account: account, session: .signedIn(user: "vesper.listener"))
    }

    /// QA only (`-VespertineTidalLive`, on a test library with an in-memory credential store): takes a sign-in made outside the
    /// app (a TIDAL credential, as the Keychain item holds it), so a rebuilt test copy needs no second sign-in. False when the
    /// data isn't one.
    func adoptTidalCredentialForQA(_ data: Data) -> Bool {
        guard credentials is MemoryCredentialStore, let credential = try? JSONDecoder().decode(TidalCredential.self, from: data),
              let clean = try? JSONEncoder().encode(credential),
              let account = try? accounts(Tidal.providerID).first?.streamedAccount?.account ?? core.addAccount(Tidal.providerID, name: Tidal.name)
        else { return false }
        try? credentials.save(clean, provider: Tidal.providerID, account: account)
        // A provider made before (an account kept by the test library) read the empty store once and keeps that: make it again.
        core.setEnabled(enabled.subtracting([Tidal.providerID]))
        core.setEnabled(enabled)
        signedIn(Tidal.providerID, account: account, session: .signedIn(user: credential.userName ?? ""))
        return true
    }

    // MARK: TIDAL's client

    /// Checks a TIDAL client file the listener pasted or imported, keeps it (readable by this user only) and signs in with
    /// it from now on. Answers nil when it worked, else the sentence to show; a file that can't be read changes nothing.
    func installTidalClient(_ data: Data) -> String? {
        do {
            let credentials = try TidalConfig.install(data, at: tidalFile)
            useTidal(.available(credentials, origin: .listener))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Deletes the listener's own TIDAL client file: the build's own is used again, or TIDAL is not available.
    func removeTidalClient() {
        TidalConfig.removeListenerFile(at: tidalFile)
        let bundled = TidalConfig.availability(bundled: tidalBundled, listener: nil)
        useTidal(bundled)
    }

    /// Registers TIDAL's provider for a new client (or none). Providers made with the old one are let go first, so nothing
    /// signs in or refreshes with a client that is no longer chosen.
    private func useTidal(_ availability: TidalConfig.Availability) {
        let wasOn = enabled
        core.setEnabled(enabled.subtracting([Tidal.providerID]))
        tidal = availability
        if let credentials = availability.credentials {
            let descriptor = makeTidal(credentials)
            core.register(descriptor)
            if let quality = StreamingCore.storedQuality(defaults, descriptor: descriptor) { core.setQualityCeiling(quality, for: descriptor.id) }
            Self.applyImmersive(descriptor, core: core, defaults: defaults)
        } else {
            core.unregister(Tidal.providerID)
        }
        core.setEnabled(wasOn)
        library.streamingVisibilityChanged()
        if wasOn.contains(Tidal.providerID) { refresh(Tidal.providerID) }
        qualityVersion += 1
    }

    /// Turns a provider on or off. Off: its work is cancelled, a song of its that is playing stops, its songs leave the queue
    /// and every list, and nothing more is sent. Nothing is deleted: the accounts, their songs and their Keychain items are
    /// there again when it is turned back on.
    func setOn(_ on: Bool, _ id: String) {
        guard core.descriptor(id) != nil, enabled.contains(id) != on else { return }
        defaults.set(on, forKey: StreamingCore.enabledKey(id))
        if on { enabled.insert(id) } else { enabled.remove(id) }
        if !on { player?.providerTurnedOff(id) }
        core.setEnabled(enabled)
        core.playReports = reporting.intersection(enabled)
        library.streamingVisibilityChanged()
        if on {
            refresh(id)
        } else {
            states = states.filter { StreamLocation.account(of: $0.key)?.provider != id }
        }
    }

    /// The provider's accounts; none while it is off.
    func accounts(_ id: String) -> [LibrarySource] {
        guard enabled.contains(id) else { return [] }
        return library.streamedAccounts.filter { $0.streamedAccount?.provider == id }
    }

    func state(_ source: LibrarySource) -> AccountState { states[source.path] ?? AccountState() }

    /// The account a song comes from, while its provider is on.
    func account(of track: Track) -> LibrarySource? {
        guard let ref = track.streamRef, enabled.contains(ref.provider) else { return nil }
        let path = StreamLocation.sourcePath(provider: ref.provider, account: ref.account)
        return library.streamedAccounts.first { $0.path == path }
    }

    /// When the account's server asked to wait, until when.
    func waitingUntil(_ source: LibrarySource) -> Date? {
        if let previewWaiting, source.streamedAccount?.provider == Tidal.providerID { return previewWaiting }
        guard let account = source.streamedAccount, let until = core.provider(account.provider, account: account.account)?.waitingUntil,
              until > .now else { return nil }
        return until
    }

    // MARK: Accounts

    /// Reads, from the Keychain only, whether each of the provider's accounts is signed in.
    private func refresh(_ id: String) {
        for source in (try? core.accounts(id)) ?? [] { refresh(source) }
    }

    private func refresh(_ source: LibrarySource) {
        guard let account = source.streamedAccount, let provider = core.provider(account.provider, account: account.account) else { return }
        let path = source.path
        Task { [weak self] in
            let session = await provider.session()
            let remembered = await provider.rememberedSignIn()
            let limit = await provider.signInQualityLimit()
            self?.states[path, default: AccountState()].session = session
            self?.states[path, default: AccountState()].server = remembered?.server
            self?.states[path, default: AccountState()].limit = limit
        }
    }

    /// What was last signed in with, for filling the fields again. From the Keychain item; never the secret.
    func remembered(_ source: LibrarySource) async -> (server: String, user: String)? {
        guard let account = source.streamedAccount else { return nil }
        return await core.provider(account.provider, account: account.account)?.rememberedSignIn()
    }

    /// Signs in to a server: a new account when `source` is nil. Answers nil when it worked, else the sentence to show.
    /// What was typed is handed to the provider and kept nowhere else.
    func signIn(_ id: String, source: LibrarySource? = nil, name: String, request: ProviderSignIn) async -> String? {
        do {
            let account: String, made: Bool
            if let existing = source?.streamedAccount?.account {
                (account, made) = (existing, false)
            } else {
                let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                account = try core.addAccount(id, name: typed.isEmpty ? Self.defaultName(server: request.server) : typed)
                made = true
            }
            guard let provider = core.provider(id, account: account) else { throw StreamingError.off }
            let path = StreamLocation.sourcePath(provider: id, account: account)
            do {
                let session = try await provider.signIn(request)
                states[path, default: AccountState()].session = session
                states[path, default: AccountState()].server = await provider.rememberedSignIn()?.server
                states[path, default: AccountState()].problem = nil
            } catch {
                // A server that was never signed in to leaves no empty account behind.
                if made { try? await core.removeAccount(id, account: account) }
                throw error
            }
            sync(id, account: account)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The server's host, for an account the listener gave no name. Kept with the library like a folder's name.
    static func defaultName(server: String) -> String? {
        (try? OpenSubsonicAddress.parse(server))?.host
    }

    /// A sign-in on the service's own terms finished (`ServiceSignIn`): the account says so, and its library is listed.
    func signedIn(_ id: String, account: String, session: ProviderSession) {
        let path = StreamLocation.sourcePath(provider: id, account: account)
        states[path, default: AccountState()].session = session
        states[path, default: AccountState()].problem = nil
        if let provider = core.provider(id, account: account) {
            Task { [weak self] in self?.states[path, default: AccountState()].limit = await provider.signInQualityLimit() }
        }
        sync(id, account: account)
    }

    /// Deletes the account's Keychain item. Its songs stay listed until it signs in again or is removed.
    func signOut(_ source: LibrarySource) {
        guard let account = source.streamedAccount, let provider = core.provider(account.provider, account: account.account) else { return }
        let path = source.path
        Task { [weak self] in
            await provider.signOut()
            self?.states[path, default: AccountState()].session = .signedOut
        }
    }

    /// Signs the account out and takes it and its songs out of the library.
    func remove(_ source: LibrarySource) {
        guard let account = source.streamedAccount else { return }
        let path = source.path
        player?.accountRemoved(provider: account.provider, account: account.account)
        Task { [weak self] in
            try? await self?.core.removeAccount(account.provider, account: account.account)
            self?.states[path] = nil
        }
    }

    func sync(_ source: LibrarySource) {
        guard let account = source.streamedAccount else { return }
        sync(account.provider, account: account.account)
    }

    /// Lists the account's library again, in the background. Cancelled if its provider is turned off meanwhile.
    private func sync(_ id: String, account: String) {
        let path = StreamLocation.sourcePath(provider: id, account: account)
        guard states[path]?.syncing != true else { return }
        states[path, default: AccountState()].syncing = true
        states[path, default: AccountState()].listed = 0
        states[path, default: AccountState()].problem = nil
        let core = core, artwork = library.artwork
        let progress: @Sendable (Int) -> Void = { [weak self] count in
            guard let self else { return }
            Task { @MainActor in self.listed(count, path) }
        }
        let started = core.start(id) { [weak self] in
            let result: Result<StreamSyncSummary, Error>
            if let waiting = await self?.tidalSync?.beforePull(id) {
                // This fork: writes made here not sent yet; a pull now would undo them.
                result = .failure(StreamingError.server(waiting))
            } else {
                do {
                    result = .success(try await core.sync(id, account: account, artwork: artwork, progress: progress))
                } catch {
                    result = .failure(error)
                }
            }
            await self?.synced(path, id: id, result)
        }
        if started == nil { states[path]?.syncing = false }
    }

    private func failed(_ message: String, _ path: String) { states[path]?.problem = message }

    private func listed(_ count: Int, _ path: String) {
        if states[path]?.syncing == true { states[path]?.listed = count }
    }

    private func synced(_ path: String, id: String, _ result: Result<StreamSyncSummary, Error>) {
        // Turned off meanwhile: its state is gone and stays gone.
        guard enabled.contains(id), states[path] != nil else { return }
        states[path]?.syncing = false
        switch result {
        case .success(let summary):
            states[path]?.lastSync = summary
        case .failure(let error):
            if error is CancellationError || (error as? StreamingError) == .off { return }
            states[path]?.problem = error.localizedDescription
            if (error as? StreamingError) == .signedOut { states[path]?.session = .signedOut }
        }
    }

    // MARK: TIDAL in the sidebar

    /// The library's playlists that stand for TIDAL's (the sidebar lists them under TIDAL rather than with the listener's own).
    private(set) var tidalPlaylists: Set<Int64> = []
    /// This fork: writes to TIDAL made here; they go before a pull, and a heart not sent now waits with them.
    @ObservationIgnored weak var tidalSync: TidalSyncModel?

    func refreshTidalPlaylists(_ database: LibraryDatabase) {
        let ids = isOn(Tidal.providerID) ? ((try? database.streamedPlaylistIDs(provider: Tidal.providerID)) ?? []) : []
        if ids != tidalPlaylists { tidalPlaylists = ids }
    }

    // MARK: What the server is told

    func reports(_ id: String) -> Bool { reporting.contains(id) }

    /// "Tell the server what I play": the provider's own switch, off by default, apart from the one that turns it on.
    func setReports(_ on: Bool, _ id: String) {
        defaults.set(on, forKey: StreamingCore.playReportsKey(id))
        if on { reporting.insert(id) } else { reporting.remove(id) }
        core.playReports = reporting.intersection(enabled)
    }

    /// A song stopped because its server sent nothing for too long: the account says so (in Settings and on its page) until
    /// the server answers again, and the player says the same. Nil when the song's provider is off.
    func unanswered(_ track: Track) -> String? {
        guard let source = account(of: track) else { return nil }
        let message = PlayerController.notAnswering(source.displayName)
        states[source.path, default: AccountState()].problem = message
        return message
    }

    /// What the listener calls the server a song is on.
    func serverName(of track: Track) -> String? { account(of: track)?.displayName }

    /// A song from the server plays: it is answering again.
    func answered(_ track: Track) {
        guard let source = account(of: track), states[source.path]?.problem == PlayerController.notAnswering(source.displayName) else { return }
        states[source.path]?.problem = nil
    }

    /// A streamed song counted as played. Its server hears of it only with the provider's play reports on.
    func played(_ track: Track, at date: Date) {
        guard let ref = track.streamRef, reporting.contains(ref.provider), enabled.contains(ref.provider) else { return }
        let core = core
        core.start(ref.provider) { await core.reportPlayed(track, at: date) }
    }

    /// The library's favorite changed for these songs: those on a server are starred or unstarred there too.
    func favoriteChanged(_ favorite: Bool, tracks: [Track]) {
        for track in tracks {
            guard let ref = track.streamRef, enabled.contains(ref.provider) else { continue }
            let core = core, path = StreamLocation.sourcePath(provider: ref.provider, account: ref.account)
            core.start(ref.provider) { [weak self] in
                do {
                    try await core.setStarred(favorite, track: track)
                } catch {
                    await self?.failed(error.localizedDescription, path)
                    await self?.tidalSync?.favoriteNotSent(track, favorite: favorite, error: error)
                }
            }
        }
    }
}
