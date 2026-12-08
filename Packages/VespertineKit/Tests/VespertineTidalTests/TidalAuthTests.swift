//
// Vespertine: signing in to TIDAL against the fake TIDAL on 127.0.0.1. TIDAL's own page with PKCE, the code typed on TIDAL's
// site (pending, slow down, expired, declined), keeping only what is needed in the Keychain, and keeping it fresh: one
// refresh at a time, a stale token that meets a newer one, and a refresh TIDAL refuses, which signs the account out.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineStreaming
@testable import VespertineTidal

/// Waits for something that will happen, without a deadline it could miss on a busy machine. The long stop only ends a run that
/// would never end.
enum Patience {
    static func until(giveUpAfter: TimeInterval = 90, _ condition: @Sendable () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(giveUpAfter)
        while !(await condition()) {
            if Date() > end { return await condition() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    private let time = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

@Suite("TIDAL sign-in")
struct TidalAuthTests {
    struct Rig {
        let server: FakeTidal
        let auth: TidalAuth
        let store: MemoryCredentialStore
        let clock: TestClock
        let gate: RequestGate
        let pauses: Locked<[TimeInterval]>
    }

    private func rig(client: TidalClientCredentials = FakeTidal.credentials) async throws -> Rig {
        let server = try await FakeTidal()
        let store = MemoryCredentialStore()
        let clock = TestClock()
        let gate = RequestGate()
        let pauses = Locked<[TimeInterval]>([])
        let auth = TidalAuth(account: "acct", store: store, client: client, endpoints: server.endpoints,
                             http: TidalHTTP(session: TidalHTTP.makeSession(timeout: 20), gate: gate),
                             now: { clock.now }, pause: { seconds in pauses.withLock { $0.append(seconds) } })
        return Rig(server: server, auth: auth, store: store, clock: clock, gate: gate, pauses: pauses)
    }

    private func kept(_ store: MemoryCredentialStore) throws -> TidalCredential? {
        try store.load(provider: Tidal.providerID, account: "acct").map { try JSONDecoder().decode(TidalCredential.self, from: $0) }
    }

    /// Signs in with a device code TIDAL approves at once, and answers the credential kept.
    private func signedIn(_ rig: Rig) async throws -> TidalCredential {
        rig.server.change { $0.nextPolls = [.approved] }
        let challenge = try await rig.auth.begin(.deviceCode)
        return try await rig.auth.finish(challenge, .waitForDeviceCode)
    }

    // MARK: PKCE

    @Test("A PKCE verifier is 43 base64url characters and its challenge is the S256 of RFC 7636's example")
    func pkceShape() {
        let example = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(example.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let random = PKCE.random()
        #expect(random.verifier.count == 43)
        #expect(random.verifier.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(PKCE.random().verifier != random.verifier)
    }

    @Test("TIDAL's page is asked for a code with an S256 challenge, the page client and the redirect; nothing is sent until then")
    func pageURL() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let challenge = try await rig.auth.begin(.browser)
        guard case .browser(let url, let prefix) = challenge else { Issue.record("not a page"); return }
        #expect(prefix == TidalClientCredentials.defaultRedirectURI)
        #expect(url.absoluteString.hasPrefix(rig.server.base.absoluteString + "/login/authorize?"))
        var items: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { items[item.name] = item.value }
        #expect(items["response_type"] == "code")
        #expect(items["client_id"] == FakeTidal.pkceClient.id)
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"]?.count == 43)
        #expect(items["redirect_uri"] == TidalClientCredentials.defaultRedirectURI)
        #expect(items["client_unique_key"]?.count == 16)
        #expect(items["state"]?.isEmpty == false)
        #expect(items["client_secret"] == nil, "a secret never goes in an address")
        #expect(rig.server.requests.isEmpty)
        #expect(rig.store.isEmpty)
    }

    @Test("The page's code is exchanged with the verifier, the account and country are asked for, and the tokens are kept")
    func pageSignIn() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.tokenNamesUser = false }
        let challenge = try await rig.auth.begin(.browser)
        guard case .browser(let url, _) = challenge else { Issue.record("not a page"); return }
        let credential = try await rig.auth.finish(challenge, .redirect(rig.server.approve(url)))
        #expect(credential.method == .page)
        #expect(credential.clientID == FakeTidal.pkceClient.id)
        #expect(credential.userID == "31415926")
        #expect(credential.countryCode == "NL")
        #expect(credential.qualityLimit == nil, "the page's sign-in is sent Max")
        #expect(credential.expiresAt == rig.clock.now.addingTimeInterval(604_800))
        #expect(try kept(rig.store) == credential)
        // A real account often has no name but its email (seen live): the session is nameless, so the app says "Signed in"
        // rather than "Signed in as TIDAL". An email is never shown.
        #expect(await rig.auth.session() == .signedIn(user: ""), "no name was given, and an email is never shown")

        let exchange = try #require(rig.server.requests("/v1/oauth2/token").first)
        #expect(exchange.form["grant_type"] == "authorization_code")
        #expect(exchange.form["code_verifier"]?.count == 43)
        #expect(exchange.form["scope"] == "r_usr+w_usr+w_sub")
        #expect(rig.server.requests("/v1/sessions").first?.authorization == "Bearer \(credential.accessToken!)")
    }

    @Test("A redirect TIDAL doesn't echo the state on is taken; a wrong state, an error or no code is a declined sign-in")
    func pageRedirects() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        var challenge = try await rig.auth.begin(.browser)
        guard case .browser(let url, let prefix) = challenge else { Issue.record("not a page"); return }
        await #expect(throws: StreamingError.signInDeclined) { try await rig.auth.finish(challenge, .redirect(rig.server.approve(url, state: "someone-else"))) }
        await #expect(throws: StreamingError.signInDeclined) { try await rig.auth.finish(challenge, .redirect(URL(string: prefix + "?error=access_denied")!)) }
        await #expect(throws: StreamingError.signInDeclined) { try await rig.auth.finish(challenge, .redirect(URL(string: prefix + "?state=x")!)) }
        await #expect(throws: StreamingError.signInDeclined) { try await rig.auth.finish(challenge, .redirect(URL(string: "https://elsewhere.example/?code=1")!)) }
        #expect(rig.store.isEmpty)
        #expect(rig.server.requests("/v1/oauth2/token").isEmpty)

        challenge = try await rig.auth.begin(.browser)
        guard case .browser(let fresh, _) = challenge else { Issue.record("not a page"); return }
        #expect(try await rig.auth.finish(challenge, .redirect(rig.server.approve(fresh, echoState: false))).method == .page)
    }

    @Test("A code exchanged with the wrong verifier is refused, and a challenge begun again replaces the old one")
    func pageWrongVerifier() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await rig.auth.begin(.browser)
        guard case .browser(let url, _) = first else { Issue.record("not a page"); return }
        let redirect = rig.server.approve(url, echoState: false)
        let second = try await rig.auth.begin(.browser)
        await #expect(throws: StreamingError.signInExpired) { try await rig.auth.finish(first, .redirect(redirect)) }
        // The second sign-in's verifier doesn't match the first's challenge.
        await #expect(throws: StreamingError.signedOut) { try await rig.auth.finish(second, .redirect(redirect)) }
        #expect(rig.store.isEmpty)
    }

    @Test("Without a page client the page sign-in is not available in this build")
    func noPageClient() async throws {
        let rig = try await rig(client: TidalClientCredentials(deviceCode: FakeTidal.deviceClient))
        defer { rig.server.stop() }
        await #expect(throws: StreamingError.notAvailableInThisBuild) { try await rig.auth.begin(.browser) }
    }

    // MARK: Device code

    @Test("A device code: shown with TIDAL's link, asked about every interval, slowed down when TIDAL says so, then kept")
    func deviceCode() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.nextPolls = [.pending, .slowDown, .pending, .approved] }
        let challenge = try await rig.auth.begin(.deviceCode)
        guard case .deviceCode(let code, let link, let expires, let interval) = challenge else { Issue.record("not a code"); return }
        #expect(code == "VSPR-QRTT")
        #expect(link.absoluteString == "https://link.tidal.com/VSPR-QRTT")
        #expect(expires == rig.clock.now.addingTimeInterval(300))
        #expect(interval == 2)
        #expect(rig.store.isEmpty)

        let credential = try await rig.auth.finish(challenge, .waitForDeviceCode)
        #expect(rig.pauses.withLock { $0 } == [2, 7, 7])
        #expect(credential.method == .deviceCode)
        #expect(credential.qualityLimit == .lossless, "TIDAL sends a device code's sign-in CD quality at most")
        #expect(credential.userName == "vesper.listener")
        #expect(await rig.auth.session() == .signedIn(user: "vesper.listener"))
        let polls = rig.server.requests("/v1/oauth2/token")
        #expect(polls.count == 4)
        #expect(polls.allSatisfy { $0.form["client_secret"] == FakeTidal.deviceClient.secret && $0.form["scope"] == "r_usr w_usr w_sub" })
        #expect(rig.server.requests("/v1/sessions").isEmpty, "the token answer named the account")
    }

    @Test("A device code TIDAL says expired, or one the clock has passed, ends the sign-in; a declined one too; nothing is kept")
    func deviceCodeEnds() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.nextPolls = [.pending, .expired] }
        var challenge = try await rig.auth.begin(.deviceCode)
        await #expect(throws: StreamingError.signInExpired) { try await rig.auth.finish(challenge, .waitForDeviceCode) }

        rig.server.change { $0.nextPolls = [.denied] }
        challenge = try await rig.auth.begin(.deviceCode)
        await #expect(throws: StreamingError.signInDeclined) { try await rig.auth.finish(challenge, .waitForDeviceCode) }

        rig.server.change { $0.nextPolls = [.pending] }
        challenge = try await rig.auth.begin(.deviceCode)
        let before = rig.server.requests("/v1/oauth2/token").count
        rig.clock.advance(301)
        await #expect(throws: StreamingError.signInExpired) { try await rig.auth.finish(challenge, .waitForDeviceCode) }
        #expect(rig.server.requests("/v1/oauth2/token").count == before, "an expired code isn't asked about")
        #expect(rig.store.isEmpty)
    }

    @Test("Cancelling the wait gives the sign-in up")
    func deviceCodeCancelled() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.nextPolls = [.pending] }
        let challenge = try await rig.auth.begin(.deviceCode)
        let auth = rig.auth
        let waiting = Task { try await auth.finish(challenge, .waitForDeviceCode) }
        #expect(await Patience.until { rig.server.requests("/v1/oauth2/token").count >= 3 })
        waiting.cancel()
        await #expect(throws: (any Error).self) { try await waiting.value }
        #expect(rig.store.isEmpty)
    }

    // MARK: Keeping it fresh

    @Test("A token good for more than a minute is used as it is; one that isn't is refreshed first, with the same client")
    func refreshAhead() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await signedIn(rig)
        #expect(try await rig.auth.current().accessToken == first.accessToken)
        #expect(rig.server.requests.filter { $0.form["grant_type"] == "refresh_token" }.isEmpty)

        rig.clock.advance(604_800 - 59)
        let renewed = try await rig.auth.current()
        #expect(renewed.accessToken != first.accessToken)
        #expect(renewed.refreshToken == first.refreshToken, "TIDAL sent no new refresh token, so the old one stays")
        #expect(renewed.expiresAt == rig.clock.now.addingTimeInterval(604_800))
        #expect(try kept(rig.store) == renewed)
        let refresh = try #require(rig.server.requests.first { $0.form["grant_type"] == "refresh_token" })
        #expect(refresh.form["client_id"] == FakeTidal.deviceClient.id)
        #expect(refresh.form["client_secret"] == FakeTidal.deviceClient.secret)
        #expect(refresh.form["refresh_token"] == first.refreshToken)
        #expect(await rig.auth.refreshCount == 1)
    }

    @Test("Two requests that meet one turned-down token send one refresh, and both get the new token")
    func singleFlight() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await signedIn(rig)
        let stale = try #require(first.accessToken)
        rig.server.change { $0.holdRefresh = true }
        let auth = rig.auth
        let a = Task { try await auth.turnedDown(stale) }
        #expect(await Patience.until { rig.server.requests.contains { $0.form["grant_type"] == "refresh_token" } })
        let b = Task { try await auth.turnedDown(stale) }
        #expect(await Patience.until { await auth.refreshJoins == 1 })
        rig.server.change { $0.holdRefresh = false }
        let (one, two) = (try await a.value, try await b.value)
        #expect(one.accessToken == two.accessToken)
        #expect(one.accessToken != stale)
        #expect(rig.server.requests.filter { $0.form["grant_type"] == "refresh_token" }.count == 1)

        // A request that still holds the stale token after the refresh is given the new one, without another refresh.
        #expect(try await auth.turnedDown(stale).accessToken == one.accessToken)
        #expect(await auth.refreshCount == 1)
        // The new one turned down too is refreshed again.
        #expect(try await auth.turnedDown(try #require(one.accessToken)).accessToken != one.accessToken)
        #expect(await auth.refreshCount == 2)
    }

    @Test("A refresh TIDAL refuses signs the account out: the tokens leave the Keychain item, the name stays")
    func refreshRefused() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await signedIn(rig)
        rig.server.change { $0.refreshRefusal = (400, "invalid_grant") }
        await #expect(throws: StreamingError.signedOut) { try await rig.auth.turnedDown(first.accessToken!) }
        let stripped = try #require(try kept(rig.store))
        #expect(stripped.accessToken == nil)
        #expect(stripped.refreshToken == nil)
        #expect(stripped.userName == "vesper.listener")
        #expect(stripped.userID == first.userID)
        #expect(await rig.auth.session() == .signedOut)
        let before = rig.server.requests.count
        await #expect(throws: StreamingError.signedOut) { try await rig.auth.current() }
        #expect(rig.server.requests.count == before, "nothing more is sent with a sign-in TIDAL turned down")
    }

    @Test("A refresh that fails for another reason keeps the sign-in for the next try")
    func refreshFailsSoftly() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await signedIn(rig)
        rig.server.change { $0.tokenMood = .broken }
        await #expect(throws: StreamingError.status(500)) { try await rig.auth.turnedDown(first.accessToken!) }
        #expect(try kept(rig.store) == first)
        rig.server.change { $0.tokenMood = .fine }
        #expect(try await rig.auth.turnedDown(first.accessToken!).accessToken != first.accessToken)
    }

    @Test("TIDAL asking to wait at sign-in closes the gate, and the next request isn't sent until the wait is over")
    func askedToWait() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.tokenMood = .tooMany(retryAfter: 120) }
        await #expect(throws: StreamingError.askedToWait(seconds: 120)) { try await rig.auth.begin(.deviceCode) }
        #expect(rig.gate.waitingUntil != nil)
        let before = rig.server.requests.count
        let error = await #expect(throws: StreamingError.self) { try await rig.auth.begin(.deviceCode) }
        if case .askedToWait = error {} else { Issue.record("not asked to wait: \(String(describing: error))") }
        #expect(rig.server.requests.count == before)
    }

    @Test("Signing out deletes the Keychain item; a refresh that was running then keeps nothing")
    func signOutDuringRefresh() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let first = try await signedIn(rig)
        rig.server.change { $0.holdRefresh = true }
        let auth = rig.auth
        let refreshing = Task { try await auth.turnedDown(first.accessToken!) }
        #expect(await Patience.until { rig.server.requests.contains { $0.form["grant_type"] == "refresh_token" } })
        await auth.signOut()
        rig.server.change { $0.holdRefresh = false }
        await #expect(throws: (any Error).self) { try await refreshing.value }
        #expect(rig.store.isEmpty)
        #expect(await auth.session() == .signedOut)
    }

    @Test("What TIDAL's OAuth refusals mean, and a failure's text never carries a token or an address")
    func refusals() {
        func body(_ error: String) -> Data { Data(#"{"error": "\#(error)"}"#.utf8) }
        #expect(TidalAuth.refusal(body("invalid_grant"), status: 400) == .signedOut)
        #expect(TidalAuth.refusal(body("access_denied"), status: 400) == .signInDeclined)
        #expect(TidalAuth.refusal(body("expired_token"), status: 400) == .signInExpired)
        #expect(TidalAuth.refusal(Data(), status: 401) == .signedOut)
        #expect(TidalAuth.refusal(Data(), status: 502) == .status(502))
        #expect(TidalAuth.refusal(Data(#"{"userMessage": "Try later"}"#.utf8), status: 400) == .server("Try later"))
        let leaky = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "failed for access-7"])
        #expect(TidalHTTP.reason(leaky, secrets: ["access-7"]) == "NSError")
        let address = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "https://auth.tidal.com/v1/oauth2/token?x timed out"])
        #expect(TidalHTTP.reason(address, secrets: []) == "URLError \(URLError.Code.timedOut.rawValue)")
    }
}
