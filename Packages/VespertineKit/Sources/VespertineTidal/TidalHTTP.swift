//
// Vespertine: TIDAL (unofficial, beta). Where TIDAL's requests go, and the one door they all go through: the provider's
// request gate (docs/STREAMING.md, rule 5). A token rides in a header, never in an address, and nothing of a request is
// logged or kept.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineStreaming

/// TIDAL's addresses. Tests and the QA hook put all of them on one local server.
public struct TidalEndpoints: Sendable, Equatable {
    /// The OAuth endpoints: `token` and `device_authorization`.
    public var auth: URL
    /// TIDAL's sign-in page: `authorize`.
    public var login: URL
    /// The private API TIDAL's own apps use, version 1.
    public var api: URL
    /// Covers and pictures, by their UUID.
    public var images: URL
    /// TIDAL's public API (version 2), whose track manifests send Dolby Atmos.
    public var openAPI: URL

    public init(auth: URL, login: URL, api: URL, images: URL, openAPI: URL = URL(string: "https://openapi.tidal.com/v2")!) {
        self.auth = auth
        self.login = login
        self.api = api
        self.images = images
        self.openAPI = openAPI
    }

    public static let tidal = TidalEndpoints(auth: URL(string: "https://auth.tidal.com/v1/oauth2")!,
                                             login: URL(string: "https://login.tidal.com")!,
                                             api: URL(string: "https://api.tidal.com/v1")!,
                                             images: URL(string: "https://resources.tidal.com/images")!,
                                             openAPI: URL(string: "https://openapi.tidal.com/v2")!)

    /// Everything under one address of a fake TIDAL: `<base>/v1/oauth2`, `<base>/login`, `<base>/v1`, `<base>/images`, `<base>/v2`.
    public static func local(_ base: URL) -> TidalEndpoints {
        TidalEndpoints(auth: base.appending(path: "v1/oauth2"), login: base.appending(path: "login"), api: base.appending(path: "v1"),
                       images: base.appending(path: "images"), openAPI: base.appending(path: "v2"))
    }
}

/// Sends TIDAL's requests through one gate. A server that asks to wait (429, or 503 with a Retry-After) closes the gate until
/// it said, and the request is refused at once while it is closed.
struct TidalHTTP: Sendable {
    let session: URLSession
    let gate: RequestGate

    /// An ephemeral session: no cookies, no cache, no credentials of the system's, redirects only within TIDAL's https hosts.
    static func makeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: TidalRedirects(), delegateQueue: nil)
    }

    /// One request through the gate. Answers whatever status came back but the ones that close the gate.
    func send(_ request: URLRequest, _ priority: RequestPriority, secrets: [String] = []) async throws -> (Data, HTTPURLResponse) {
        let gate = gate
        let session = session
        return try await gate.run(priority) {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw StreamingError.notAnswering(Self.reason(error, secrets: secrets))
            }
            guard let http = response as? HTTPURLResponse else { throw StreamingError.malformedAnswer }
            let retry = RequestGate.retryAfter(http)
            if http.statusCode == 429 || (http.statusCode == 503 && retry != nil) {
                gate.askedToWait(retryAfter: retry)
                throw StreamingError.askedToWait(seconds: retry ?? RequestGate.defaultWait)
            }
            return (data, http)
        }
    }

    /// A POST of an HTML form.
    static func form(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(fields.map { "\(encoded($0.0))=\(encoded($0.1))" }.joined(separator: "&").utf8)
        return request
    }

    /// Unreserved characters stay; everything else, "+" and "&" among it, is percent-encoded.
    static func encoded(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// `url` with `items` added to its query, encoded as `encoded(_:)` does.
    static func url(_ url: URL, _ items: [(String, String)]) -> URL {
        guard !items.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let added = items.map { "\(encoded($0.0))=\(encoded($0.1))" }.joined(separator: "&")
        parts.percentEncodedQuery = [parts.percentEncodedQuery, added].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        return parts.url ?? url
    }

    /// The system's sentence for a failed request ("Could not connect to the server."). Should it ever carry an address or a
    /// secret, the plain name of the failure is given in its place.
    static func reason(_ error: any Error, secrets: [String]) -> String {
        let text = error.localizedDescription
        if text.contains("://") || text.contains("?") || secrets.contains(where: { !$0.isEmpty && text.contains($0) }) {
            return (error as? URLError).map { "URLError \($0.code.rawValue)" } ?? String(describing: type(of: error))
        }
        return text
    }
}

/// Follows a redirect only to the same host, and never from https to http: a token is not sent on to somewhere else.
final class TidalRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url, from.host?.lowercased() == to.host?.lowercased(),
              !(from.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https") else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Reads TIDAL's JSON leniently: ids and numbers arrive as numbers or strings.
enum TidalJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data), let dictionary = object as? [String: Any] else {
            throw StreamingError.malformedAnswer
        }
        return dictionary
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: text.isEmpty ? nil : text
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.stringValue
        default: nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.intValue
        case let text as String: Int(text)
        default: nil
        }
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.doubleValue
        case let text as String: Double(text)
        default: nil
        }
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let number as NSNumber: number.boolValue
        case let text as String: ["true", "1"].contains(text.lowercased()) ? true : (["false", "0"].contains(text.lowercased()) ? false : nil)
        default: nil
        }
    }
}
