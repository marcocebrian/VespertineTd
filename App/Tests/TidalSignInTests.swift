//
// Vespertine: TIDAL (unofficial, beta) in the app. Registered only when the build or the listener has a client to sign in
// with, so without one it is never made; a client file the listener imports is checked before it is kept; the quality
// ceiling starts at Max and keeps the listener's choice; and the sign-in on the service's own terms, from the choice of
// way to signed in, failed, or given up (which leaves no account behind). A fake provider stands in for TIDAL: nothing here
// reaches a network.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
import VespertineStreaming
import VespertineTidal
@testable import Vespertine

/// A provider signed in to on its own terms, as TIDAL is. The device code waits until the test approves or declines it.
private nonisolated final class OAuthProvider: StreamingProvider, @unchecked Sendable {
    struct Notes: Sendable {
        var made = 0
        var answer: Bool?
    }
    static let redirect = "https://service.example/done"
    let id = Tidal.providerID
    let account: String
    let capabilities: ProviderCapabilities = [.library, .catalog]
    let playbackMode = ProviderPlaybackMode.engine
    let storagePolicy = ProviderStoragePolicy.transientCacheOnly
    let notes: Locked<Notes>
    let credentials: any CredentialStore

    init(account: String, credentials: any CredentialStore, notes: Locked<Notes>) {
        self.account = account
        self.credentials = credentials
        self.notes = notes
        notes.withLock { $0.made += 1 }
    }

    static func descriptor(_ notes: Locked<Notes>) -> ProviderDescriptor {
        ProviderDescriptor(id: Tidal.providerID, name: Tidal.name, capabilities: [.library, .catalog], playbackMode: .engine,
                           storagePolicy: .transientCacheOnly, authStyle: .oauth(methods: [.browser, .deviceCode]), qualityCeiling: .max) { account, credentials in
            OAuthProvider(account: account, credentials: credentials, notes: notes)
        }
    }

    func session() async -> ProviderSession {
        credentials.load(provider: id, account: account) == nil ? .signedOut : .signedIn(user: "vesper.listener")
    }
    func signIn(_ request: ProviderSignIn) async throws -> ProviderSession { throw StreamingError.unsupported }
    func beginSignIn(_ method: SignInMethod) async throws -> SignInChallenge {
        switch method {
        case .browser: .browser(url: URL(string: "https://service.example/login?x=1")!, redirectPrefix: Self.redirect)
        case .deviceCode: .deviceCode(userCode: "VSPR-QRTT", verificationURL: URL(string: "https://link.service.example")!,
                                      expires: Date().addingTimeInterval(300), interval: 2)
        }
    }
    func finishSignIn(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> ProviderSession {
        switch answer {
        case .redirect(let url):
            guard url.absoluteString.hasPrefix(Self.redirect) else { throw StreamingError.signInDeclined }
            try credentials.save(Data("page".utf8), provider: id, account: account)
        case .waitForDeviceCode:
            while notes.withLock({ $0.answer }) == nil {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(5))
            }
            guard notes.withLock({ $0.answer }) == true else { throw StreamingError.signInDeclined }
            try credentials.save(Data("code".utf8), provider: id, account: account)
        }
        return .signedIn(user: "vesper.listener")
    }
    func signInQualityLimit() async -> StreamQuality? {
        credentials.load(provider: id, account: account).map { String(decoding: $0, as: UTF8.self) } == "code" ? .lossless : nil
    }
    func signOut() async { credentials.delete(provider: id, account: account) }
    func search(_ text: String, limit: Int) async throws -> [StreamedSong] { [] }
    func library(progress: @escaping @Sendable (Int) -> Void) async throws -> ProviderLibrary { ProviderLibrary() }
    func tracks(of albumID: String) async throws -> [StreamedSong] { [] }
    func openStream(_ songID: String) throws -> any RemoteCacheReader { throw StreamingError.unsupported }
    func artwork(_ coverArt: String) async throws -> Data { throw StreamingError.unsupported }
    var waitingUntil: Date? { nil }
}

@Suite("TIDAL in the app", .serialized) @MainActor
struct TidalSignInTests {
    private struct Scratch {
        let root: URL
        let defaults: UserDefaults
        let suite: String
        let library: LibraryStore
        let credentials: MemoryCredentialStore
        let notes: Locked<OAuthProvider.Notes>
        var clientFile: URL { root.appending(path: "support/tidal-client.json") }
    }

    private func scratch() throws -> Scratch {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-app-tidal-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("defaults.plist").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        _ = AppSettings(defaults: defaults, dataDirectory: root)
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("library"), automaticScanning: { false },
                                       shownProviders: StreamingModel.enabled(in: defaults))
        return Scratch(root: root, defaults: defaults, suite: suite, library: library, credentials: MemoryCredentialStore(), notes: Locked(.init()))
    }

    private func clean(_ scratch: Scratch) {
        scratch.defaults.removePersistentDomain(forName: scratch.suite)
        removeScratch(scratch.root)
    }

    static let client = TidalClientCredentials(deviceCode: .init(id: "fixture-device"), pkce: .init(id: "fixture-pkce"))

    /// `bundled`: the build's own client file. None by default, whatever this test build carries (a release build has one).
    private func model(_ scratch: Scratch, tidal: TidalConfig.Availability = .available(client, origin: .bundled), bundled: URL? = nil) -> StreamingModel {
        let notes = scratch.notes
        return StreamingModel(library: scratch.library, defaults: scratch.defaults, player: nil, credentials: scratch.credentials,
                              descriptors: [], tidal: tidal, tidalFile: scratch.clientFile, tidalBundled: bundled,
                              makeTidal: { _ in OAuthProvider.descriptor(notes) })
    }

    private func until(_ condition: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(90)
        while !condition() {
            if Date() > end { return condition() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    // MARK: Registration

    @Test("Without a client, TIDAL is not available in this build: never registered, its switch does nothing")
    func notAvailable() throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch, tidal: .notAvailable)
        #expect(!streaming.isAvailable(Tidal.providerID))
        streaming.setOn(true, Tidal.providerID)
        #expect(!streaming.isOn(Tidal.providerID))
        #expect(scratch.defaults.bool(forKey: StreamingCore.enabledKey(Tidal.providerID)) == false)
        #expect(scratch.notes.withLock { $0.made } == 0)
        #expect(StreamingModel.ids.contains(Tidal.providerID), "its switch is still registered off")
    }

    @Test("With a client, TIDAL is registered off, its play reports off, and its quality ceiling at Max until lowered")
    func registeredAtMax() throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        #expect(scratch.defaults.string(forKey: StreamingCore.qualityKey(Tidal.providerID)) == "max")
        let streaming = model(scratch)
        #expect(streaming.isAvailable(Tidal.providerID) && !streaming.isOn(Tidal.providerID))
        #expect(!streaming.reports(Tidal.providerID))
        #expect(streaming.quality(Tidal.providerID) == .max)
        #expect(scratch.notes.withLock { $0.made } == 0, "off: nothing made")
        streaming.setQuality(.lossless, Tidal.providerID)
        #expect(streaming.quality(Tidal.providerID) == .lossless)
        #expect(model(scratch).quality(Tidal.providerID) == .lossless, "the choice is kept")
    }

    @Test("A client file the listener imports is checked before it is kept (0600), and removing it makes TIDAL unavailable again")
    func importClient() throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch, tidal: .notAvailable)
        #expect(streaming.installTidalClient(Data("not json".utf8)) != nil)
        #expect(!streaming.isAvailable(Tidal.providerID))
        #expect(!FileManager.default.fileExists(atPath: scratch.clientFile.path))
        #expect(streaming.installTidalClient(Data(#"{"clientId": "fixture-device", "pkceClientId": "fixture-pkce"}"#.utf8)) == nil)
        #expect(streaming.isAvailable(Tidal.providerID))
        #expect(streaming.tidal == .available(TidalClientCredentials(deviceCode: .init(id: "fixture-device"), pkce: .init(id: "fixture-pkce")), origin: .listener))
        let mode = try FileManager.default.attributesOfItem(atPath: scratch.clientFile.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        streaming.removeTidalClient()
        #expect(!streaming.isAvailable(Tidal.providerID))
        #expect(!FileManager.default.fileExists(atPath: scratch.clientFile.path))
    }

    @Test("In a build with its own client, removing the listener's file goes back to the build's")
    func removeClientKeepsBuilds() throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let bundled = scratch.root.appendingPathComponent("TidalClient.json")
        try Data(#"{"pkce": {"clientId": "build-pkce"}}"#.utf8).write(to: bundled)
        let streaming = model(scratch, tidal: .notAvailable, bundled: bundled)
        #expect(streaming.installTidalClient(Data(#"{"clientId": "fixture-device"}"#.utf8)) == nil)
        #expect(streaming.tidal == .available(TidalClientCredentials(deviceCode: .init(id: "fixture-device")), origin: .listener))
        streaming.removeTidalClient()
        #expect(streaming.isAvailable(Tidal.providerID))
        #expect(streaming.tidal == .available(TidalClientCredentials(pkce: .init(id: "build-pkce")), origin: .bundled))
    }

    // MARK: Signing in

    @Test("Code: the code is shown until the service says yes, then signed in at Lossless, and the account is kept")
    func deviceCode() async throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch)
        streaming.setOn(true, Tidal.providerID)
        let signIn = ServiceSignIn(Tidal.providerID, streaming: streaming)
        #expect(signIn.methods == [.browser, .deviceCode])
        #expect(signIn.phase == .choosing)
        signIn.start(.deviceCode)
        #expect(await until { if case .code = signIn.phase { true } else { false } })
        guard case .code(let code, _, _) = signIn.phase else { return }
        #expect(code == "VSPR-QRTT")
        #expect(streaming.accounts(Tidal.providerID).count == 1)
        scratch.notes.withLock { $0.answer = true }
        #expect(await until { signIn.phase == .done(user: "vesper.listener", limit: .lossless) })
        let source = try #require(streaming.accounts(Tidal.providerID).first)
        #expect(await until { streaming.state(source).session == .signedIn(user: "vesper.listener") && streaming.state(source).limit == .lossless })
        signIn.cancel()
        #expect(await until { streaming.accounts(Tidal.providerID).count == 1 }, "a finished sign-in's account stays")
    }

    @Test("Page: only the redirect ends it, and a page sign-in gets Max")
    func page() async throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch)
        streaming.setOn(true, Tidal.providerID)
        let signIn = ServiceSignIn(Tidal.providerID, streaming: streaming)
        signIn.start(.browser)
        #expect(await until { if case .page = signIn.phase { true } else { false } })
        #expect(!signIn.pageWent(to: URL(string: "https://service.example/login/step2")!))
        #expect(signIn.pageWent(to: URL(string: "\(OAuthProvider.redirect)?code=abc")!))
        #expect(await until { signIn.phase == .done(user: "vesper.listener", limit: nil) })
    }

    @Test("A sign-in turned down says why and can be tried again; giving up takes out the account made for it")
    func declinedThenCancelled() async throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch)
        streaming.setOn(true, Tidal.providerID)
        let signIn = ServiceSignIn(Tidal.providerID, streaming: streaming)
        signIn.start(.deviceCode)
        #expect(await until { if case .code = signIn.phase { true } else { false } })
        scratch.notes.withLock { $0.answer = false }
        #expect(await until { signIn.phase == .failed(StreamingError.signInDeclined.localizedDescription, method: .deviceCode) })
        #expect(streaming.accounts(Tidal.providerID).count == 1, "kept while the sheet is open, to try again")
        signIn.cancel()
        #expect(await until { streaming.accounts(Tidal.providerID).isEmpty })
    }

    @Test("Closing the sheet while the code is on screen stops asking and leaves no account")
    func cancelledWhileWaiting() async throws {
        let scratch = try scratch()
        defer { clean(scratch) }
        let streaming = model(scratch)
        streaming.setOn(true, Tidal.providerID)
        let signIn = ServiceSignIn(Tidal.providerID, streaming: streaming)
        signIn.start(.deviceCode)
        #expect(await until { if case .code = signIn.phase { true } else { false } })
        signIn.cancel()
        #expect(await until { streaming.accounts(Tidal.providerID).isEmpty })
        scratch.notes.withLock { $0.answer = true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(scratch.credentials.isEmpty, "nothing kept after giving up")
    }
}
