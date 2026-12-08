//
// Vespertine: TIDAL (unofficial, beta). Fetching a song's bytes from TIDAL's content network. The addresses come signed in
// the playback answer, so no token is ever sent with them. Requests block the thread that asks (the playback cache reads on
// its own threads), report how long the network has been silent, follow redirects only to https, and stop at once when the
// copy is cancelled.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio

/// What a fetch brought back.
struct TidalFetched: Sendable {
    var status: Int
    var data: Data
    /// The whole resource's length, from `Content-Range` (a part) or the body's own length (the whole).
    var total: Int?
}

/// Why a fetch failed.
enum TidalFetchFailure: Error, Equatable {
    /// The signed address has expired or was turned down (401, 403, 410): asking TIDAL again gives a fresh one.
    case expired
    case status(Int)
    case cancelled
    /// The system's reason.
    case network(String)
    /// The body was shorter than the server said.
    case short
}

final class TidalCDN: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Pending {
        var data = Data()
        var response: HTTPURLResponse?
        var error: (any Error)?
        let done = DispatchSemaphore(value: 0)
    }

    /// `allowsLoopbackHTTP`: the tests' and QA hook's fake TIDAL is http on this Mac.
    let allowsLoopbackHTTP: Bool
    private var session: URLSession!
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var cancelled = false
    private var reading = 0
    private var askedSince: TimeInterval
    private var lastByteAt: TimeInterval
    private let uptime: @Sendable () -> TimeInterval

    init(timeout: TimeInterval, allowsLoopbackHTTP: Bool, uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.allowsLoopbackHTTP = allowsLoopbackHTTP
        self.uptime = uptime
        askedSince = uptime()
        lastByteAt = askedSince
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit { session?.invalidateAndCancel() }

    /// Seconds since the network last sent a byte while something was asked of it; zero while nothing is asked.
    var quietFor: TimeInterval {
        lock.withLock { reading > 0 ? max(0, uptime() - max(lastByteAt, askedSince)) : 0 }
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    /// Fetches `url`, or its bytes `range` (a 200 with the whole body is taken too: `total` says which arrived).
    func get(_ url: URL, range: ClosedRange<Int>? = nil) throws -> TidalFetched {
        guard TidalStreamResolver.secure(url, allowsLoopbackHTTP: allowsLoopbackHTTP) else { throw TidalFetchFailure.status(0) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        let state = Pending()
        let refused = lock.withLock { () -> Bool in
            if cancelled { return true }
            if reading == 0 { askedSince = uptime() }
            reading += 1
            pending[task.taskIdentifier] = state
            return false
        }
        if refused { throw TidalFetchFailure.cancelled }
        defer { lock.withLock { reading -= 1; pending[task.taskIdentifier] = nil } }
        task.resume()
        state.done.wait()
        if isCancelled { throw TidalFetchFailure.cancelled }
        if let error = state.error {
            if (error as? URLError)?.code == .cancelled { throw TidalFetchFailure.cancelled }
            throw TidalFetchFailure.network(TidalHTTP.reason(error, secrets: []))
        }
        guard let response = state.response else { throw TidalFetchFailure.network("no answer") }
        switch response.statusCode {
        case 200:
            let expected = response.expectedContentLength
            if expected >= 0, Int64(state.data.count) != expected { throw TidalFetchFailure.short }
            return TidalFetched(status: 200, data: state.data, total: state.data.count)
        case 206:
            let total = Self.total(of: response)
            if let range, state.data.count != min(range.count, max(0, (total ?? Int.max) - range.lowerBound)) { throw TidalFetchFailure.short }
            return TidalFetched(status: 206, data: state.data, total: total)
        case 401, 403, 410:
            throw TidalFetchFailure.expired
        case let code:
            throw TidalFetchFailure.status(code)
        }
    }

    /// The whole length in a `Content-Range: bytes a-b/total` header.
    static func total(of response: HTTPURLResponse) -> Int? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range"), let slash = value.lastIndex(of: "/") else { return nil }
        return Int(value[value.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }

    // MARK: URLSession

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { pending[dataTask.taskIdentifier]?.response = response as? HTTPURLResponse }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            guard let state = pending[dataTask.taskIdentifier] else { return }
            if let status = state.response?.statusCode, status == 200 || status == 206 { lastByteAt = uptime() }
            // A segment is a few megabytes at most; a body far past that is not one.
            if state.data.count + data.count > 256 << 20 {
                state.error = URLError(.dataLengthExceedsMaximum)
                dataTask.cancel()
                return
            }
            state.data.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let state = lock.withLock { pending[task.taskIdentifier] }
        if let error, state?.error == nil { state?.error = error }
        state?.done.signal()
    }

    /// Redirects only to https (or, for the fake, http on this Mac): the signed address carries no token to leak, but a
    /// downgrade to plain http is never followed.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let to = request.url, TidalStreamResolver.secure(to, allowsLoopbackHTTP: allowsLoopbackHTTP) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Waits on the calling thread for async work: the playback cache opens and reads songs on threads of its own, which may
/// block, and TIDAL's requests are async. Never called on the main thread.
enum TidalBlocking {
    static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let result = Locked<Result<T, any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let outcome: Result<T, any Error>
            do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
            result.withLock { $0 = outcome }
            done.signal()
        }
        done.wait()
        return try result.withLock { $0! }.get()
    }
}
