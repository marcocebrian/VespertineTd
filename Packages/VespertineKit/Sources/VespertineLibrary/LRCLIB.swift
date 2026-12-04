//
// Vespertine: lyrics from LRCLIB (lrclib.net), for a song that has none of its own. Off until switched on in Settings;
// with the switch off nothing is asked. Answers are kept on disk, so a song is asked for once.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation

/// What LRCLIB is asked for a song: its artist and title, and its album and length when it has them (LRCLIB matches a
/// length within two seconds of its own).
public struct LRCLIBQuery: Hashable, Sendable {
    public var artist: String
    public var title: String
    public var album: String?
    /// Whole seconds; LRCLIB takes 1 to 3600.
    public var duration: Int?

    /// nil for a song without a title or an artist: LRCLIB's answer would be a guess.
    public init?(track: Track) {
        func clean(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        guard let artist = clean(track.artist) ?? clean(track.albumArtist), let title = clean(track.title) else { return nil }
        self.artist = artist
        self.title = title
        album = clean(track.album)
        let seconds = track.duration.isFinite ? Int(track.duration.rounded()) : 0
        duration = (1...3600).contains(seconds) ? seconds : nil
    }

    public var url: URL {
        var parts = URLComponents(url: LRCLIBClient.endpoint, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "artist_name", value: artist), URLQueryItem(name: "track_name", value: title)]
        if let album { items.append(URLQueryItem(name: "album_name", value: album)) }
        if let duration { items.append(URLQueryItem(name: "duration", value: String(duration))) }
        parts.queryItems = items
        return parts.url!
    }

    /// The name of the file its answer is kept in: the same song (the same words, any capitals) is the same file.
    var cacheName: String {
        let key = [artist, title, album ?? "", duration.map(String.init) ?? ""].joined(separator: "\u{0}").lowercased()
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

/// Asks LRCLIB for a song's lyrics, one song at a time, and keeps what it answers.
///
/// Runs off the main thread and away from playback: it reads and writes only its own folder and the network. A request
/// that takes longer than `timeout` is given up. What is kept: lyrics (and "instrumental") for good, "not found" for a
/// week (LRCLIB looks for songs it was asked for and may have them later). Errors, timeouts and answers that can't be
/// read aren't kept. After "too many requests" it waits as long as LRCLIB asks before asking again. The folder is kept
/// to at most `maxFiles` answers and `maxBytes`: past either, the answers least recently written or shown go first.
public actor LRCLIBClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let endpoint = URL(string: "https://lrclib.net/api/get")!
    /// How long "not found" is believed.
    static let notFoundLifetime: TimeInterval = 7 * 86_400
    /// How long to wait after "too many requests" that doesn't say.
    public static let defaultBackOff: TimeInterval = 60
    /// Between two requests, as LRCLIB asks of its clients.
    static let spacing: Duration = .milliseconds(250)
    /// The cache's limits: an answer is a few kilobytes, so 5,000 songs' worth is far under 50 MB.
    public static let defaultMaxFiles = 5_000
    public static let defaultMaxBytes = 50 << 20

    /// LRCLIB asks for the app's name, version and home page.
    public static func userAgent(version: String) -> String {
        "Vespertine/\(version) (https://github.com/vespertineapp/Vespertine)"
    }

    private let directory: URL
    private let userAgent: String
    private let timeout: TimeInterval
    private let now: @Sendable () -> Date
    private let transport: Transport
    private let maxFiles: Int
    private let maxBytes: Int
    private var quietUntil = Date.distantPast
    private var lastAsked: ContinuousClock.Instant?

    /// `cacheDirectory` is made when the first answer is kept. `version` defaults to the app's.
    public init(cacheDirectory: URL, version: String? = nil, timeout: TimeInterval = 8,
                maxFiles: Int = LRCLIBClient.defaultMaxFiles, maxBytes: Int = LRCLIBClient.defaultMaxBytes,
                now: @escaping @Sendable () -> Date = { Date() }, transport: Transport? = nil) {
        directory = cacheDirectory
        self.maxFiles = max(maxFiles, 1)
        self.maxBytes = max(maxBytes, 1)
        userAgent = Self.userAgent(version: version
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        self.timeout = timeout
        self.now = now
        if let transport {
            self.transport = transport
        } else {
            // No cookies, no URL cache of its own (the answers are kept by this client), no waiting for a network.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout
            config.waitsForConnectivity = false
            config.urlCache = nil
            config.httpCookieStorage = nil
            let session = URLSession(configuration: config)
            self.transport = { try await session.data(for: $0) }
        }
    }

    /// The lyrics LRCLIB has for `track`: synced ones when it has them, else plain ones. nil when the switch is off
    /// (`enabled` false: nothing is asked, nothing kept is shown), for a song it doesn't know or an instrumental, and
    /// when it can't be reached in time.
    public func lyrics(for track: Track, enabled: Bool) async -> Lyrics? {
        guard enabled, let query = LRCLIBQuery(track: track) else { return nil }
        if let kept = kept(query) { return kept.lyrics }
        guard now() >= quietUntil, !Task.isCancelled else { return nil }
        guard let answer = await ask(query) else { return nil }
        keep(answer, for: query)
        return answer.lyrics
    }

    // MARK: Asking

    private func ask(_ query: LRCLIBQuery) async -> Answer? {
        if let lastAsked {
            let wait = Self.spacing - lastAsked.duration(to: .now)
            if wait > .zero { try? await Task.sleep(for: wait) }
        }
        guard !Task.isCancelled, now() >= quietUntil else { return nil }
        lastAsked = .now
        var request = URLRequest(url: query.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // The transport's own timeout, and this one around it for one that doesn't keep to it.
        let transport = transport, timeout = timeout, sent = request
        typealias Reply = (data: Data, status: Int, retryAfter: String?)
        let reply: Reply? = await withTaskGroup(of: Reply?.self) { group in
            group.addTask {
                guard let (data, response) = try? await transport(sent), let http = response as? HTTPURLResponse else { return nil }
                return (data, http.statusCode, http.value(forHTTPHeaderField: "Retry-After"))
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let reply else { return nil }
        switch reply.status {
        case 200:
            return Answer(json: reply.data, asked: now())
        case 404:
            return Answer(asked: now(), found: false)
        case 429:
            let wait = reply.retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) } ?? Self.defaultBackOff
            quietUntil = now() + min(max(wait, 1), 3600)
            return nil
        default:
            return nil
        }
    }

    // MARK: Keeping

    /// What LRCLIB answered for a song, as kept on disk.
    struct Answer: Codable, Equatable {
        var asked: Date
        var found: Bool
        var instrumental = false
        var synced: String?
        var plain: String?

        init(asked: Date, found: Bool) { self.asked = asked; self.found = found }

        /// LRCLIB's answer to /api/get; nil when it isn't one.
        init?(json: Data, asked: Date) {
            guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["id"] != nil else { return nil }
            self.asked = asked
            found = true
            instrumental = object["instrumental"] as? Bool ?? false
            synced = object["syncedLyrics"] as? String
            plain = object["plainLyrics"] as? String
        }

        var lyrics: Lyrics? {
            guard found, !instrumental else { return nil }
            if let synced = synced.flatMap({ Lyrics.parse($0, source: .online) }), synced.isSynced { return synced }
            return plain.flatMap { Lyrics.parse($0, source: .online) } ?? synced.flatMap { Lyrics.parse($0, source: .online) }
        }
    }

    private func file(for query: LRCLIBQuery) -> URL { directory.appendingPathComponent(query.cacheName, isDirectory: false) }

    /// The kept answer for `query`, unless it's a "not found" from more than a week ago or the file can't be read. A
    /// kept answer that is used is marked recent, so the songs played most are the last to leave a full cache.
    private func kept(_ query: LRCLIBQuery) -> Answer? {
        let url = file(for: query)
        guard let data = try? Data(contentsOf: url),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        if !answer.found, now().timeIntervalSince(answer.asked) > Self.notFoundLifetime { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return answer
    }

    private func keep(_ answer: Answer, for query: LRCLIBQuery) {
        guard let data = try? JSONEncoder().encode(answer) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = file(for: query)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        trim(keeping: url.lastPathComponent)
    }

    /// Removes the oldest answers (by the time they were last written or shown) until the folder is within `maxFiles`
    /// and `maxBytes`. Only this client's .json files are counted or removed; `newest`, just written, stays.
    private func trim(keeping newest: String) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                      options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, date: Date, size: Int)] = urls.compactMap { url in
            guard url.pathExtension == "json", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard files.count > maxFiles || total > maxBytes else { return }
        files.sort { $0.date != $1.date ? $0.date < $1.date : $0.url.lastPathComponent < $1.url.lastPathComponent }
        var count = files.count
        for file in files where count > maxFiles || total > maxBytes {
            guard file.url.lastPathComponent != newest else { continue }
            guard (try? FileManager.default.removeItem(at: file.url)) != nil else { continue }
            count -= 1
            total -= file.size
        }
    }
}
