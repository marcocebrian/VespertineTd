//
// Vespertine: the parts of the provider contract that services signing in on their own terms need: a sign-in on the
// service's own page or with a code (OAuth), the quality a listener lets a service send, and browsing a catalogue. A
// provider that types its sign-in into fields (OpenSubsonic) is untouched by them.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming

/// A provider that signs in with a device code or a page, the way a service does, and reaches no server.
final class OAuthFakeProvider: StreamingProvider, @unchecked Sendable {
    struct Shared: Sendable {
        var asked: [String] = []
        var ceilings: [StreamQuality?] = []
        var made = 0
        /// What the fake service answers when it is asked whether the code was typed.
        var verdict: Result<String, StreamingError> = .success("listener")
    }

    static let providerID = "oauthfake"
    static let challenge = SignInChallenge.deviceCode(userCode: "ABCD-EFGH", verificationURL: URL(string: "https://link.example/")!,
                                                      expires: Date(timeIntervalSince1970: 2_000_000_000), interval: 2)

    let id = OAuthFakeProvider.providerID
    let account: String
    let capabilities: ProviderCapabilities = [.search, .library, .catalog]
    let playbackMode = ProviderPlaybackMode.engine
    let storagePolicy = ProviderStoragePolicy.transientCacheOnly
    let shared: Locked<Shared>
    let credentials: any CredentialStore
    private let pending = Locked<SignInChallenge?>(nil)

    init(account: String, shared: Locked<Shared>, credentials: any CredentialStore) {
        self.account = account
        self.shared = shared
        self.credentials = credentials
        shared.withLock { $0.made += 1 }
    }

    static func descriptor(_ shared: Locked<Shared>, best: StreamQuality? = .max) -> ProviderDescriptor {
        ProviderDescriptor(id: providerID, name: "OAuth Fake", capabilities: [.search, .library, .catalog], playbackMode: .engine,
                           storagePolicy: .transientCacheOnly, authStyle: .oauth(methods: [.browser, .deviceCode]),
                           qualityCeiling: best) { account, credentials in
            OAuthFakeProvider(account: account, shared: shared, credentials: credentials)
        }
    }

    private func note(_ what: String) { shared.withLock { $0.asked.append(what) } }

    func session() async -> ProviderSession {
        guard let data = credentials.load(provider: id, account: account) else { return .signedOut }
        return .signedIn(user: String(decoding: data, as: UTF8.self))
    }

    func signIn(_ request: ProviderSignIn) async throws -> ProviderSession { throw StreamingError.unsupported }

    func beginSignIn(_ method: SignInMethod) async throws -> SignInChallenge {
        note("begin \(method.rawValue)")
        let challenge = method == .deviceCode ? Self.challenge
            : .browser(url: URL(string: "https://login.example/authorize?state=1")!, redirectPrefix: "https://login.example/done")
        pending.withLock { $0 = challenge }
        return challenge
    }

    func finishSignIn(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> ProviderSession {
        note("finish")
        guard pending.withLock({ $0 }) == challenge else { throw StreamingError.signInExpired }
        let user = try shared.withLock { $0.verdict }.get()
        try credentials.save(Data(user.utf8), provider: id, account: account)
        pending.withLock { $0 = nil }
        return .signedIn(user: user)
    }

    func signInQualityLimit() async -> StreamQuality? { .lossless }
    func signOut() async { credentials.delete(provider: id, account: account) }
    func search(_ text: String, limit: Int) async throws -> [StreamedSong] { [] }
    func library(progress: @escaping @Sendable (Int) -> Void) async throws -> ProviderLibrary { ProviderLibrary() }
    func tracks(of albumID: String) async throws -> [StreamedSong] { [] }
    func openStream(_ songID: String) throws -> any RemoteCacheReader { try openStream(songID, ceiling: nil) }

    func openStream(_ songID: String, ceiling: StreamQuality?) throws -> any RemoteCacheReader {
        shared.withLock {
            $0.asked.append("open \(songID)")
            $0.ceilings.append(ceiling)
        }
        return MemoryReader(Data(repeating: 1, count: 64), fileExtension: "flac")
    }

    func artwork(_ coverArt: String) async throws -> Data { Data() }
    var waitingUntil: Date? { nil }
}

@Suite("Provider contract: OAuth, quality, catalogue")
struct ProviderContractTests {
    private func rig(best: StreamQuality? = .max) throws -> (core: StreamingCore, shared: Locked<OAuthFakeProvider.Shared>,
                                                              typed: Locked<FakeProvider.Shared>, credentials: MemoryCredentialStore) {
        let (database, _) = try TestLibrary.files()
        let credentials = MemoryCredentialStore()
        let core = StreamingCore(database: database, credentials: credentials)
        let shared = Locked(OAuthFakeProvider.Shared())
        let typed = Locked(FakeProvider.Shared())
        core.register(OAuthFakeProvider.descriptor(shared, best: best))
        core.register(FakeProvider.descriptor(shared: typed))
        return (core, shared, typed, credentials)
    }

    @Test("Qualities are ordered High, Lossless, Max, and keep their raw values for settings")
    func qualityOrder() {
        #expect(StreamQuality.high < .lossless)
        #expect(StreamQuality.lossless < .max)
        #expect(StreamQuality.allCases.max() == .max)
        #expect(StreamQuality.allCases.map(\.rawValue) == ["high", "lossless", "max"])
    }

    @Test("A descriptor is typed with nothing to choose unless it says otherwise, and lists its sign-in methods in order")
    func descriptorDefaults() {
        let typed = FakeProvider.descriptor(shared: Locked(FakeProvider.Shared()))
        #expect(typed.authStyle == .typed)
        #expect(typed.authStyle.methods.isEmpty)
        #expect(typed.qualityCeiling == nil)
        #expect(!typed.capabilities.contains(.catalog))
        let oauth = OAuthFakeProvider.descriptor(Locked(OAuthFakeProvider.Shared()))
        #expect(oauth.authStyle.methods == [.browser, .deviceCode])
        #expect(oauth.qualityCeiling == .max)
        #expect(oauth.capabilities.contains(.catalog))
        #expect(ProviderCapabilities.catalog.rawValue == 1 << 7, "a new bit; the others keep theirs")
    }

    @Test("A typed provider can't begin or finish an OAuth sign-in, and has no sign-in limit")
    func typedRefusesOAuth() async throws {
        let (core, _, typed, _) = try rig()
        core.setEnabled([FakeProvider.descriptor(shared: typed).id])
        let provider = try #require(core.provider("fake", account: "a"))
        await #expect(throws: StreamingError.unsupported) { try await provider.beginSignIn(.deviceCode) }
        await #expect(throws: StreamingError.unsupported) { try await provider.finishSignIn(OAuthFakeProvider.challenge, .waitForDeviceCode) }
        #expect(await provider.signInQualityLimit() == nil)
    }

    @Test("An OAuth sign-in keeps nothing until it is finished, then keeps the credential in the store")
    func oauthSignIn() async throws {
        let (core, shared, _, credentials) = try rig()
        core.setEnabled([OAuthFakeProvider.providerID])
        let account = try core.addAccount(OAuthFakeProvider.providerID, name: nil)
        let provider = try #require(core.provider(OAuthFakeProvider.providerID, account: account))
        let challenge = try await provider.beginSignIn(.deviceCode)
        #expect(challenge.method == .deviceCode)
        #expect(credentials.isEmpty)
        #expect(await provider.session() == .signedOut)

        // A challenge that isn't the one begun is refused, and keeps nothing.
        let stale = SignInChallenge.browser(url: URL(string: "https://login.example/old")!, redirectPrefix: "https://login.example/done")
        await #expect(throws: StreamingError.signInExpired) { try await provider.finishSignIn(stale, .redirect(URL(string: "https://login.example/done?code=x")!)) }
        #expect(credentials.isEmpty)

        #expect(try await provider.finishSignIn(challenge, .waitForDeviceCode) == .signedIn(user: "listener"))
        #expect(await provider.session() == .signedIn(user: "listener"))
        #expect(!credentials.isEmpty)
        #expect(shared.withLock { $0.asked } == ["begin deviceCode", "finish", "finish"])
    }

    @Test("A declined sign-in keeps nothing")
    func oauthDeclined() async throws {
        let (core, shared, _, credentials) = try rig()
        shared.withLock { $0.verdict = .failure(.signInDeclined) }
        core.setEnabled([OAuthFakeProvider.providerID])
        let provider = try #require(core.provider(OAuthFakeProvider.providerID, account: "a"))
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(_, let prefix) = challenge else { Issue.record("not a page"); return }
        await #expect(throws: StreamingError.signInDeclined) { try await provider.finishSignIn(challenge, .redirect(URL(string: prefix + "?error=access_denied")!)) }
        #expect(credentials.isEmpty)
    }

    @Test("While an OAuth provider is off it is never made, so no sign-in can begin and nothing is read")
    func oauthOffIsOff() throws {
        let (core, shared, _, credentials) = try rig()
        core.setEnabled([])
        #expect(core.provider(OAuthFakeProvider.providerID, account: "a") == nil)
        #expect(shared.withLock { $0.made } == 0)
        #expect(credentials.loadCount == 0)
    }

    @Test("The quality ceiling starts at the provider's best, can be lowered, is never raised past it, and reaches openStream")
    func ceilingReachesTheStream() throws {
        let (core, shared, typed, _) = try rig(best: .lossless)
        core.setEnabled([OAuthFakeProvider.providerID, "fake"])
        let account = try core.addAccount(OAuthFakeProvider.providerID, name: nil)
        let ref = StreamLocation.Ref(provider: OAuthFakeProvider.providerID, account: account, id: "t1")
        #expect(core.qualityCeiling(OAuthFakeProvider.providerID) == .lossless)
        _ = try core.open(ref)
        core.setQualityCeiling(.max, for: OAuthFakeProvider.providerID)
        #expect(core.qualityCeiling(OAuthFakeProvider.providerID) == .lossless, "never past what the provider can send")
        _ = try core.open(ref)
        core.setQualityCeiling(.high, for: OAuthFakeProvider.providerID)
        _ = try core.open(ref)
        #expect(shared.withLock { $0.ceilings } == [.lossless, .lossless, .high])

        // A provider with nothing to choose is opened with no ceiling, and setting one does nothing.
        core.setQualityCeiling(.high, for: "fake")
        #expect(core.qualityCeiling("fake") == nil)
        let typedAccount = try core.addAccount("fake", name: nil)
        typed.withLock { $0.streams["s1"] = (Data(repeating: 2, count: 32), "flac") }
        _ = try core.open(StreamLocation.Ref(provider: "fake", account: typedAccount, id: "s1"))
        #expect(typed.withLock { $0.asked }.contains("open s1"), "the typed provider's own openStream(_:) still answers")
    }

    @Test("Defaults register the quality at the provider's best, and a stored quality is kept within it")
    func qualityDefaults() throws {
        let suite = "streaming-quality-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let best = OAuthFakeProvider.descriptor(Locked(OAuthFakeProvider.Shared()), best: .max)
        let typed = FakeProvider.descriptor(shared: Locked(FakeProvider.Shared()))
        StreamingCore.registerDefaults(defaults, descriptors: [best, typed])
        #expect(StreamingCore.qualityKey(OAuthFakeProvider.providerID) == "streaming.oauthfake.quality")
        #expect(defaults.string(forKey: StreamingCore.qualityKey(OAuthFakeProvider.providerID)) == "max")
        #expect(defaults.object(forKey: StreamingCore.qualityKey("fake")) == nil)
        #expect(defaults.object(forKey: StreamingCore.enabledKey(OAuthFakeProvider.providerID)) as? Bool == false)
        #expect(defaults.object(forKey: StreamingCore.playReportsKey(OAuthFakeProvider.providerID)) as? Bool == false)
        #expect(StreamingCore.storedQuality(defaults, descriptor: best) == .max)

        defaults.set("lossless", forKey: StreamingCore.qualityKey(OAuthFakeProvider.providerID))
        #expect(StreamingCore.storedQuality(defaults, descriptor: best) == .lossless)
        defaults.set("max", forKey: StreamingCore.qualityKey(OAuthFakeProvider.providerID))
        let lower = OAuthFakeProvider.descriptor(Locked(OAuthFakeProvider.Shared()), best: .lossless)
        #expect(StreamingCore.storedQuality(defaults, descriptor: lower) == .lossless)
        defaults.set("sparkly", forKey: StreamingCore.qualityKey(OAuthFakeProvider.providerID))
        #expect(StreamingCore.storedQuality(defaults, descriptor: best) == .max)
        #expect(StreamingCore.storedQuality(defaults, descriptor: typed) == nil)
    }

    @Test("The refusals a service's stream can meet name the service, in a plain sentence")
    func refusalSentences() {
        #expect(StreamingError.protectedStream(service: "TIDAL").errorDescription == "TIDAL sent a protected stream, which Vespertine can’t play.")
        #expect(StreamingError.previewOnly(service: "TIDAL").errorDescription?.hasPrefix("TIDAL ") == true)
        #expect(StreamingError.notStreamable(service: "TIDAL").errorDescription?.hasPrefix("TIDAL ") == true)
        for error in [StreamingError.signInExpired, .signInDeclined] {
            #expect(error.errorDescription?.isEmpty == false)
            #expect(error.errorDescription?.contains("—") == false)
        }
    }
}
