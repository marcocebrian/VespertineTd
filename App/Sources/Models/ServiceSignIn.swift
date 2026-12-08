//
// Vespertine: signing in to a service on its own terms (TIDAL): its own sign-in page in a window that keeps nothing, or a
// short code typed on its site. One sign-in from start to end: choosing a way, the page or the code, waiting for the
// service, then signed in or a sentence saying why not. Vespertine never sees the password. An account made for a sign-in
// that never finished is taken out again, so giving up leaves nothing behind.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Observation
import VespertineLibrary
import VespertineStreaming

@Observable
@MainActor
final class ServiceSignIn {
    enum Phase: Equatable {
        /// The ways offered, the recommended first.
        case choosing
        /// Asking the service for a page or a code.
        case starting(SignInMethod)
        /// The service's page is showing; it ends by going to an address that starts with `redirectPrefix`.
        case page(url: URL, redirectPrefix: String)
        /// The code is on screen, until `expires`.
        case code(userCode: String, url: URL, expires: Date)
        /// The service said yes; the sign-in is being kept.
        case finishing
        /// Signed in. `limit`: the best the sign-in lets the service send, when less than the provider's.
        case done(user: String, limit: StreamQuality?)
        /// Didn't work: the sentence to show. `method`: the way that was tried, to try it again.
        case failed(String, method: SignInMethod?)
    }

    let id: String
    let methods: [SignInMethod]
    private(set) var phase: Phase = .choosing

    @ObservationIgnored private let streaming: StreamingModel
    /// The account signed in to: one that exists (signing in again), or one made for this sign-in.
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var made = false
    @ObservationIgnored private var challenge: SignInChallenge?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Bumped by every start and by cancelling: what an older attempt finds out afterwards is ignored.
    @ObservationIgnored private var attempt = 0

    /// `source`: an account to sign in to again; nil makes a new one when a sign-in starts.
    init(_ id: String, source: LibrarySource? = nil, streaming: StreamingModel) {
        self.id = id
        self.streaming = streaming
        methods = streaming.descriptor(id)?.authStyle.methods ?? []
        account = source?.streamedAccount?.account
    }

    var isWorking: Bool {
        switch phase {
        case .starting, .finishing: true
        default: false
        }
    }

    /// Starts a sign-in the given way. A sign-in already under way is given up first.
    func start(_ method: SignInMethod) {
        stopTask()
        attempt += 1
        let attempt = attempt
        phase = .starting(method)
        task = Task { [weak self] in await self?.run(method, attempt) }
    }

    private func run(_ method: SignInMethod, _ attempt: Int) async {
        do {
            let provider = try provider()
            let challenge = try await provider.beginSignIn(method)
            guard attempt == self.attempt else { return }
            self.challenge = challenge
            switch challenge {
            case .browser(let url, let prefix):
                phase = .page(url: url, redirectPrefix: prefix)
            case .deviceCode(let code, let url, let expires, _):
                phase = .code(userCode: code, url: url, expires: expires)
                try await finish(provider, challenge, .waitForDeviceCode, attempt)
            }
        } catch {
            fail(error, method, attempt)
        }
    }

    /// The service's page went to `url`. Answers whether it was the sign-in's end (the window then stops loading it).
    @discardableResult
    func pageWent(to url: URL) -> Bool {
        guard case .page(_, let prefix) = phase, url.absoluteString.hasPrefix(prefix), let challenge else { return false }
        let attempt = attempt
        phase = .finishing
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.finish(try self.provider(), challenge, .redirect(url), attempt)
            } catch {
                self.fail(error, .browser, attempt)
            }
        }
        return true
    }

    private func finish(_ provider: any StreamingProvider, _ challenge: SignInChallenge, _ answer: SignInAnswer, _ attempt: Int) async throws {
        let session = try await provider.finishSignIn(challenge, answer)
        guard attempt == self.attempt, let account else { return }
        phase = .finishing
        let limit = await provider.signInQualityLimit()
        guard attempt == self.attempt else { return }
        made = false
        streaming.signedIn(id, account: account, session: session)
        if case .signedIn(let user) = session {
            phase = .done(user: user, limit: limit)
        } else {
            phase = .failed(StreamingError.signInDeclined.localizedDescription, method: challenge.method)
        }
    }

    private func fail(_ error: any Error, _ method: SignInMethod, _ attempt: Int) {
        guard attempt == self.attempt, !(error is CancellationError) else { return }
        phase = .failed(error.localizedDescription, method: method)
    }

    /// The provider for the account, making the account first if there is none yet.
    private func provider() throws -> any StreamingProvider {
        if account == nil {
            account = try streaming.core.addAccount(id, name: streaming.descriptor(id)?.name)
            made = true
        }
        guard let account, let provider = streaming.core.provider(id, account: account) else { throw StreamingError.off }
        return provider
    }

    /// Back to the ways offered, giving up what was under way.
    func back() {
        stopTask()
        attempt += 1
        phase = .choosing
    }

    /// Gives the sign-in up (the sheet closed). An account made for it and never signed in is taken out.
    func cancel() {
        stopTask()
        attempt += 1
        if made, let account {
            made = false
            self.account = nil
            let core = streaming.core, id = id
            Task { try? await core.removeAccount(id, account: account) }
        }
    }

    /// QA only (`-VespertineTidalSignIn`): shows the sign-in at a given step, with nothing asked of the service.
    func previewForQA(_ phase: Phase) {
        stopTask()
        self.phase = phase
    }

    private func stopTask() {
        task?.cancel()
        task = nil
        challenge = nil
    }
}
