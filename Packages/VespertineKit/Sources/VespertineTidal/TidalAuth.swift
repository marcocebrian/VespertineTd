//
// Vespertine: TIDAL (unofficial, beta). Signing in to TIDAL and keeping the sign-in fresh. Two ways, as TIDAL's own apps
// have: TIDAL's own sign-in page with PKCE (RFC 7636), which TIDAL sends up to Max to, and a code typed on TIDAL's site
// (device authorization, RFC 8628), which TIDAL sends at most Lossless to. Vespertine never sees the password. The tokens
// are kept in the Keychain only, refreshed once at a time a minute before they expire (or when TIDAL turns one down), and a
// refresh TIDAL refuses signs the account out: its tokens are taken out of the Keychain item.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
import Security
import VespertineStreaming

/// What is kept in the Keychain for one TIDAL account. The tokens are taken out when TIDAL stops accepting them; the rest
/// stays, to say who to sign in as again.
public struct TidalCredential: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        /// TIDAL's own sign-in page (PKCE).
        case page
        /// A code typed on TIDAL's site.
        case deviceCode
    }

    public var method: Method
    /// The client that signed in: a refresh must name the same one.
    public var clientID: String
    public var userID: String
    public var countryCode: String
    /// The name the account goes by, for display.
    public var userName: String?
    public var accessToken: String?
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(method: Method, clientID: String, userID: String, countryCode: String, userName: String? = nil,
                accessToken: String? = nil, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.method = method
        self.clientID = clientID
        self.userID = userID
        self.countryCode = countryCode
        self.userName = userName
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Whether anything in it can still reach TIDAL.
    public var canSignIn: Bool { accessToken != nil || refreshToken != nil }

    /// The same without its tokens: what stays when TIDAL no longer accepts them.
    var withoutSecret: TidalCredential {
        TidalCredential(method: method, clientID: clientID, userID: userID, countryCode: countryCode, userName: userName)
    }

    /// The best TIDAL sends this sign-in: CD quality for a device code.
    public var qualityLimit: StreamQuality? { method == .deviceCode ? .lossless : nil }

    var secrets: [String] { [accessToken, refreshToken].compactMap { $0 } }
}

/// The PKCE pieces of one page sign-in.
struct PKCE: Sendable, Equatable {
    /// 32 random bytes, base64url without padding (43 characters).
    let verifier: String
    /// The SHA-256 of the verifier, base64url without padding.
    let challenge: String

    init(verifier: String) {
        self.verifier = verifier
        challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func random() -> PKCE { PKCE(verifier: base64url(randomBytes(32))) }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        }
        return Data(bytes)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public actor TidalAuth {
    /// What TIDAL's own apps ask for: read and write the user's collection, and stream.
    static let scope = "r_usr+w_usr+w_sub"
    static let deviceScope = "r_usr w_usr w_sub"
    /// A token is refreshed this long before it expires.
    static let refreshMargin: TimeInterval = 60
    /// RFC 8628: a "slow_down" adds this to the interval.
    static let slowDownStep: TimeInterval = 5

    private let provider: String
    private let account: String
    private let store: any CredentialStore
    private let client: TidalClientCredentials
    private let endpoints: TidalEndpoints
    private let http: TidalHTTP
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void

    private enum Pending {
        case page(challenge: SignInChallenge, pkce: PKCE, uniqueKey: String, state: String)
        case device(challenge: SignInChallenge, deviceCode: String)

        var challenge: SignInChallenge {
            switch self {
            case .page(let challenge, _, _, _), .device(let challenge, _): challenge
            }
        }
    }

    private var pending: Pending?
    private var loaded = false
    private var credential: TidalCredential?
    private var refreshing: Task<TidalCredential, Error>?
    /// How many refreshes were sent (tests: two requests that meet one expired token send one).
    private(set) var refreshCount = 0
    /// How many callers waited for a refresh another had started.
    private(set) var refreshJoins = 0

    /// `pause`: how the device-code poll waits between asks (tests pass one that doesn't).
    init(provider: String = Tidal.providerID, account: String, store: any CredentialStore, client: TidalClientCredentials,
         endpoints: TidalEndpoints, http: TidalHTTP, now: @escaping @Sendable () -> Date = Date.init,
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.provider = provider
        self.account = account
        self.store = store
        self.client = client
        self.endpoints = endpoints
        self.http = http
        self.now = now
        self.pause = pause
    }

    // MARK: The Keychain item

    /// The account's item, read once and kept in memory while the provider lives.
    public func stored() -> TidalCredential? {
        if !loaded {
            loaded = true
            credential = store.load(provider: provider, account: account).flatMap { try? JSONDecoder().decode(TidalCredential.self, from: $0) }
        }
        return credential
    }

    private func keep(_ credential: TidalCredential) throws {
        try store.save(try JSONEncoder().encode(credential), provider: provider, account: account)
        self.credential = credential
        loaded = true
    }

    /// Signed in under the name the account goes by. An account TIDAL names by its email only (common) is signed in with
    /// no name: the email is never shown, and the app then says just "Signed in".
    public func session() -> ProviderSession {
        guard let credential = stored(), credential.canSignIn else { return .signedOut }
        return .signedIn(user: credential.userName ?? "")
    }

    public func signOut() {
        refreshing?.cancel()
        refreshing = nil
        pending = nil
        store.delete(provider: provider, account: account)
        credential = nil
        loaded = true
    }

    // MARK: Signing in

    public func begin(_ method: SignInMethod) async throws -> SignInChallenge {
        switch method {
        case .browser: return try beginPage()
        case .deviceCode: return try await beginDevice()
        }
    }

    private func beginPage() throws -> SignInChallenge {
        guard let pkceClient = client.pkce else { throw StreamingError.notAvailableInThisBuild }
        let pkce = PKCE.random()
        let uniqueKey = PKCE.randomBytes(8).map { String(format: "%02x", $0) }.joined()
        let state = PKCE.base64url(PKCE.randomBytes(16))
        let url = TidalHTTP.url(endpoints.login.appending(path: "authorize"), [
            ("response_type", "code"), ("redirect_uri", client.redirectURI), ("client_id", pkceClient.id), ("lang", "EN"),
            ("appMode", "android"), ("client_unique_key", uniqueKey), ("code_challenge", pkce.challenge),
            ("code_challenge_method", "S256"), ("restrict_signup", "true"), ("state", state),
        ])
        let challenge = SignInChallenge.browser(url: url, redirectPrefix: client.redirectURI)
        pending = .page(challenge: challenge, pkce: pkce, uniqueKey: uniqueKey, state: state)
        return challenge
    }

    private func beginDevice() async throws -> SignInChallenge {
        guard let deviceClient = client.deviceCode else { throw StreamingError.notAvailableInThisBuild }
        let request = TidalHTTP.form(endpoints.auth.appending(path: "device_authorization"),
                                     [("client_id", deviceClient.id), ("scope", Self.deviceScope)])
        let (data, response) = try await http.send(request, .browsing)
        guard response.statusCode == 200 else { throw Self.refusal(data, status: response.statusCode) }
        let answer = try TidalJSON.object(data)
        guard let deviceCode = TidalJSON.string(answer["deviceCode"]), let userCode = TidalJSON.string(answer["userCode"]) else {
            throw StreamingError.malformedAnswer
        }
        var link = TidalJSON.string(answer["verificationUriComplete"]) ?? TidalJSON.string(answer["verificationUri"]) ?? "link.tidal.com"
        if !link.contains("://") { link = "https://" + link }
        guard let verification = URL(string: link), verification.scheme?.lowercased() == "https" else { throw StreamingError.malformedAnswer }
        let expires = now().addingTimeInterval(max(30, TidalJSON.double(answer["expiresIn"]) ?? 300))
        let interval = min(60, max(1, TidalJSON.double(answer["interval"]) ?? 2))
        let challenge = SignInChallenge.deviceCode(userCode: userCode, verificationURL: verification, expires: expires, interval: interval)
        pending = .device(challenge: challenge, deviceCode: deviceCode)
        return challenge
    }

    /// Finishes the sign-in `challenge` began. A challenge that isn't the one pending (begun again since, or never) is refused.
    public func finish(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> TidalCredential {
        guard let pending, pending.challenge == challenge else { throw StreamingError.signInExpired }
        let tokens: [String: Any]
        let method: TidalCredential.Method
        let clientID: String
        switch (pending, answer) {
        case (.page(_, let pkce, let uniqueKey, let state), .redirect(let url)):
            let code = try Self.code(from: url, redirect: client.redirectURI, state: state)
            guard let pkceClient = client.pkce else { throw StreamingError.notAvailableInThisBuild }
            let request = TidalHTTP.form(endpoints.auth.appending(path: "token"), [
                ("code", code), ("client_id", pkceClient.id), ("grant_type", "authorization_code"), ("redirect_uri", client.redirectURI),
                ("scope", Self.scope), ("code_verifier", pkce.verifier), ("client_unique_key", uniqueKey),
            ])
            let (data, response) = try await http.send(request, .browsing, secrets: [code, pkce.verifier])
            guard response.statusCode == 200 else { throw Self.refusal(data, status: response.statusCode) }
            tokens = try TidalJSON.object(data)
            (method, clientID) = (.page, pkceClient.id)
        case (.device(let challenge, let deviceCode), .waitForDeviceCode):
            guard let deviceClient = client.deviceCode else { throw StreamingError.notAvailableInThisBuild }
            tokens = try await poll(challenge, deviceCode: deviceCode, client: deviceClient)
            (method, clientID) = (.deviceCode, deviceClient.id)
        default:
            throw StreamingError.unsupported
        }
        guard self.pending?.challenge == challenge else { throw StreamingError.signInExpired }
        self.pending = nil
        let credential = try await describe(tokens, method: method, clientID: clientID)
        try keep(credential)
        return credential
    }

    /// The code in the address TIDAL's page went to. An error there is the listener's or TIDAL's no.
    static func code(from url: URL, redirect: String, state: String) throws -> String {
        guard url.absoluteString.hasPrefix(redirect), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw StreamingError.signInDeclined
        }
        var items: [String: String] = [:]
        for item in parts.queryItems ?? [] { items[item.name] = item.value ?? "" }
        if items["error"] != nil { throw StreamingError.signInDeclined }
        // TIDAL may not echo the state back; when it does, it must be this sign-in's.
        if let echoed = items["state"], echoed != state { throw StreamingError.signInDeclined }
        guard let code = items["code"], !code.isEmpty else { throw StreamingError.signInDeclined }
        return code
    }

    /// Asks TIDAL every `interval` seconds whether the code was typed, until it says yes or no, or the code expires.
    private func poll(_ challenge: SignInChallenge, deviceCode: String, client deviceClient: TidalClientCredentials.Client) async throws -> [String: Any] {
        guard case .deviceCode(_, _, let expires, var interval) = challenge else { throw StreamingError.unsupported }
        var fields = [("client_id", deviceClient.id), ("device_code", deviceCode),
                      ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"), ("scope", Self.deviceScope)]
        if let secret = deviceClient.secret { fields.insert(("client_secret", secret), at: 1) }
        let request = TidalHTTP.form(endpoints.auth.appending(path: "token"), fields)
        while true {
            try Task.checkCancellation()
            guard now() < expires else { throw StreamingError.signInExpired }
            guard pending?.challenge == challenge else { throw StreamingError.signInExpired }
            let (data, response) = try await http.send(request, .browsing, secrets: [deviceCode, deviceClient.secret ?? ""])
            if response.statusCode == 200 { return try TidalJSON.object(data) }
            let error = (try? TidalJSON.object(data)).flatMap { TidalJSON.string($0["error"]) }
            switch error {
            case "authorization_pending": break
            case "slow_down": interval += Self.slowDownStep
            case "expired_token": throw StreamingError.signInExpired
            case "access_denied": throw StreamingError.signInDeclined
            default: throw Self.refusal(data, status: response.statusCode)
            }
            try await pause(interval)
        }
    }

    /// Makes the Keychain item from a token answer, asking TIDAL's sessions endpoint for the account and its country when
    /// the answer doesn't say.
    private func describe(_ tokens: [String: Any], method: TidalCredential.Method, clientID: String) async throws -> TidalCredential {
        guard let access = TidalJSON.string(tokens["access_token"]) else { throw StreamingError.malformedAnswer }
        let user = tokens["user"] as? [String: Any] ?? [:]
        var userID = TidalJSON.string(tokens["user_id"]) ?? TidalJSON.string(user["userId"])
        var country = TidalJSON.string(user["countryCode"])
        if userID == nil || country == nil {
            var request = URLRequest(url: endpoints.api.appending(path: "sessions"), cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await http.send(request, .browsing, secrets: [access])
            guard response.statusCode == 200 else { throw Self.refusal(data, status: response.statusCode) }
            let session = try TidalJSON.object(data)
            userID = userID ?? TidalJSON.string(session["userId"])
            country = country ?? TidalJSON.string(session["countryCode"])
        }
        guard let userID, let country, country.count == 2 else { throw StreamingError.malformedAnswer }
        let name = [user["username"], user["nickname"], user["firstName"]].lazy.compactMap { TidalJSON.string($0) }
            .first { !$0.contains("@") }
        return TidalCredential(method: method, clientID: clientID, userID: userID, countryCode: country.uppercased(), userName: name,
                               accessToken: access, refreshToken: TidalJSON.string(tokens["refresh_token"]),
                               expiresAt: now().addingTimeInterval(TidalJSON.double(tokens["expires_in"]) ?? 3600))
    }

    /// What a refusal of TIDAL's OAuth endpoints means for the listener.
    static func refusal(_ data: Data, status: Int) -> StreamingError {
        let answer = try? TidalJSON.object(data)
        switch answer.flatMap({ TidalJSON.string($0["error"]) }) {
        case "invalid_grant", "invalid_client", "unauthorized_client": return .signedOut
        case "access_denied": return .signInDeclined
        case "expired_token": return .signInExpired
        default: break
        }
        if status == 401 || status == 403 { return .signedOut }
        if let message = answer.flatMap({ TidalJSON.string($0["userMessage"]) ?? TidalJSON.string($0["error_description"]) }), message.count < 300 {
            return .server(message)
        }
        return .status(status)
    }

    // MARK: Keeping the sign-in fresh

    /// A credential whose access token is good for at least another minute, refreshed first when it isn't.
    public func current(_ priority: RequestPriority = .browsing) async throws -> TidalCredential {
        guard let credential = stored(), credential.canSignIn else { throw StreamingError.signedOut }
        if fresh(credential) { return credential }
        return try await refresh(credential, priority)
    }

    private func fresh(_ credential: TidalCredential) -> Bool {
        guard credential.accessToken != nil, let expires = credential.expiresAt else { return false }
        return expires.timeIntervalSince(now()) > Self.refreshMargin
    }

    /// TIDAL turned `token` down (401). Refreshes once, unless the sign-in already moved on since `token` was handed out, in
    /// which case the newer one is answered: two requests that meet one stale token send one refresh.
    public func turnedDown(_ token: String, _ priority: RequestPriority = .browsing) async throws -> TidalCredential {
        guard let credential = stored(), credential.canSignIn else { throw StreamingError.signedOut }
        if credential.accessToken != token, fresh(credential) { return credential }
        return try await refresh(credential, priority)
    }

    /// One refresh at a time: a caller that comes while one is running waits for it.
    private func refresh(_ credential: TidalCredential, _ priority: RequestPriority) async throws -> TidalCredential {
        if let running = refreshing {
            refreshJoins += 1
            return try await running.value
        }
        guard let refreshToken = credential.refreshToken else {
            strip(credential)
            throw StreamingError.signedOut
        }
        let fields = refreshFields(credential, refreshToken: refreshToken)
        let http = http
        let request = TidalHTTP.form(endpoints.auth.appending(path: "token"), fields.fields)
        let task = Task<TidalCredential, Error> { [now] in
            let (data, response) = try await http.send(request, priority, secrets: [refreshToken, fields.secret ?? ""])
            guard response.statusCode == 200 else { throw Self.refusal(data, status: response.statusCode) }
            let answer = try TidalJSON.object(data)
            guard let access = TidalJSON.string(answer["access_token"]) else { throw StreamingError.malformedAnswer }
            var renewed = credential
            renewed.accessToken = access
            renewed.refreshToken = TidalJSON.string(answer["refresh_token"]) ?? refreshToken
            renewed.expiresAt = now().addingTimeInterval(TidalJSON.double(answer["expires_in"]) ?? 3600)
            return renewed
        }
        refreshing = task
        refreshCount += 1
        defer { refreshing = nil }
        let outcome = await task.result
        // Signed out, or signed in again, while it ran: what the listener did since is what stays.
        guard let kept = stored(), kept.refreshToken == refreshToken, kept.accessToken == credential.accessToken else {
            guard let kept = stored(), kept.canSignIn else { throw StreamingError.signedOut }
            return kept
        }
        switch outcome {
        case .success(let renewed):
            try keep(renewed)
            return renewed
        case .failure(StreamingError.signedOut):
            strip(credential)
            throw StreamingError.signedOut
        case .failure(let error):
            // TIDAL didn't answer, or asked to wait: the sign-in is kept for the next try.
            throw error
        }
    }

    private func refreshFields(_ credential: TidalCredential, refreshToken: String) -> (fields: [(String, String)], secret: String?) {
        // The client that signed in, with its secret when the file has one.
        let known = [client.pkce, client.deviceCode].compactMap { $0 }.first { $0.id == credential.clientID }
        var fields = [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", credential.clientID)]
        if let secret = known?.secret { fields.append(("client_secret", secret)) }
        fields.append(("scope", credential.method == .page ? Self.scope : Self.deviceScope))
        return (fields, known?.secret)
    }

    /// TIDAL no longer accepts `credential`: its tokens are taken out of the Keychain item, so nothing is sent with them
    /// again. A credential that was replaced meanwhile is left alone.
    private func strip(_ credential: TidalCredential) {
        guard let kept = stored(), kept.refreshToken == credential.refreshToken, kept.accessToken == credential.accessToken else { return }
        try? keep(kept.withoutSecret)
    }
}
