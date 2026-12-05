//
// Vespertine: lyrics from LRCLIB: never asked while the switch is off, asked politely, answers kept on disk.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineLibrary

/// Stands in for the network: answers from a list, and keeps every request it was given.
private final class FakeLRCLIB: @unchecked Sendable {
    enum Reply { case status(Int, String), fail(URLError), hang }
    private let lock = NSLock()
    private var replies: [Reply]
    private var made: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var requests: [URLRequest] { lock.withLock { made } }

    var transport: LRCLIBClient.Transport {
        { [self] request in
            let reply: Reply = lock.withLock {
                made.append(request)
                return replies.isEmpty ? .status(500, "") : replies.removeFirst()
            }
            switch reply {
            case .status(let code, let body):
                let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!
                return (Data(body.utf8), response)
            case .fail(let error):
                throw error
            case .hang:
                // A server that doesn't answer for an hour, then does: only the client's own deadline (cancelling
                // this) ends it sooner, and an answer it waited for would be shown and kept.
                try await Task.sleep(for: .seconds(3600))
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
                return (Data(LRCLIBTests.synced.utf8), response)
            }
        }
    }
}

/// A clock the tests move by hand.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

@Suite struct LRCLIBTests {
    fileprivate static let synced = #"""
        {"id":3396226,"trackName":"I Want to Live","artistName":"Borislav Slavov","albumName":"Baldur's Gate 3 (Original Game Soundtrack)",
         "duration":233,"instrumental":false,"plainLyrics":"I feel your breath upon my neck\nA soft caress",
         "syncedLyrics":"[00:17.12] I feel your breath upon my neck\n[00:21.84] A soft caress"}
        """#
    private static let plainOnly = #"{"id":1,"instrumental":false,"plainLyrics":"Only words\nNo times","syncedLyrics":null}"#
    private static let instrumental = #"{"id":2,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}"#
    private static let notFound = #"{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}"#

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lrclib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func song(_ path: String = "/nowhere/Song.flac", artist: String? = "Borislav Slavov", title: String = "I Want to Live",
                      album: String? = "Baldur's Gate 3 (Original Game Soundtrack)", duration: Double = 233.4) -> Track {
        var t = Track.stub(path: path)
        t.artist = artist; t.title = title; t.album = album; t.duration = duration
        return t
    }

    private func client(_ fake: FakeLRCLIB, cache: URL, clock: Clock = Clock(), timeout: TimeInterval = 5,
                        maxFiles: Int = LRCLIBClient.defaultMaxFiles, maxBytes: Int = LRCLIBClient.defaultMaxBytes) -> LRCLIBClient {
        LRCLIBClient(cacheDirectory: cache, version: "1.3.5", timeout: timeout, maxFiles: maxFiles, maxBytes: maxBytes,
                     now: { clock.now }, transport: fake.transport)
    }

    /// A kept answer for a song titled `title`, last written at `age` seconds after 2001, as the client would name it.
    @discardableResult
    private func seed(_ cache: URL, title: String, age: TimeInterval, bytes: Int = 0) throws -> URL {
        let url = cache.appendingPathComponent(try #require(LRCLIBQuery(track: song(title: title))).cacheName)
        var body = #"{"asked":0,"found":true,"instrumental":false,"plain":"words of \#(title)"}"#
        if bytes > body.utf8.count { body = body.replacingOccurrences(of: "words", with: "words" + String(repeating: " ", count: bytes - body.utf8.count)) }
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: age)], ofItemAtPath: url.path)
        return url
    }

    private func kept(_ cache: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: cache.path))
    }

    // MARK: Off means off

    @Test("With the switch off, nothing is asked: not for a song without lyrics, not for one LRCLIB knows")
    func offMakesNoRequest() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced)])
        let lrclib = client(fake, cache: cache)

        #expect(await lrclib.lyrics(for: song(), enabled: false) == nil)
        #expect(await Lyrics.find(for: song(), online: lrclib, fetchOnline: false) == nil)
        #expect(fake.requests.isEmpty)
        // Nothing was written either.
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).isEmpty)
    }

    @Test("Answers kept from when the switch was on aren't shown while it's off")
    func offIgnoresTheCache() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced)])
        let lrclib = client(fake, cache: cache)
        #expect(await lrclib.lyrics(for: song(), enabled: true) != nil)
        #expect(await lrclib.lyrics(for: song(), enabled: false) == nil)
        #expect(await Lyrics.find(for: song(), online: lrclib, fetchOnline: false) == nil)
        #expect(fake.requests.count == 1)
    }

    @Test("Lyrics of the song's own (tag, .lrc, .txt) mean LRCLIB isn't asked, even with the switch on")
    func localLyricsComeFirst() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeLRCLIB([.status(200, Self.synced)])
        let lrclib = client(fake, cache: dir.appendingPathComponent("cache", isDirectory: true))
        // What's asked here is which lyrics win, not how long a share may take (NetworkTests covers that deadline). The
        // folder is read on a GCD thread, which the rest of the package's tests can keep waiting for seconds on a loaded
        // CI machine (`deadlineWithAFullPool` fills the pool on purpose): with the app's 5 s the .txt beside the song was
        // given up there and LRCLIB asked. So a deadline only a read that never ran at all could reach.
        let deadline: TimeInterval = 300

        var tagged = song()
        tagged.lyrics = "plain words from the tag"
        #expect(await Lyrics.find(for: tagged, online: lrclib, fetchOnline: true, timeout: deadline)?.source == .embedded)

        let file = dir.appendingPathComponent("Song.flac")
        try Data().write(to: file)
        try "words beside it".write(to: dir.appendingPathComponent("Song.txt"), atomically: true, encoding: .utf8)
        #expect(await Lyrics.find(for: song(file.path), online: lrclib, fetchOnline: true, timeout: deadline)?.source == .sidecar)
        #expect(fake.requests.isEmpty)

        // With nothing of its own, the song's lyrics come from LRCLIB.
        let found = await Lyrics.find(for: song(), online: lrclib, fetchOnline: true, timeout: deadline)
        #expect(found?.source == .online)
        #expect(found?.isSynced == true)
        #expect(fake.requests.count == 1)
    }

    // MARK: The request

    @Test("One GET to /api/get with the song's artist, title, album and whole seconds, and a User-Agent that names Vespertine")
    func requestShape() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced)])
        _ = await client(fake, cache: cache).lyrics(for: song(), enabled: true)

        let request = try #require(fake.requests.first)
        #expect(request.httpMethod == "GET")
        let url = try #require(request.url)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https")
        #expect(parts.host == "lrclib.net")
        #expect(parts.path == "/api/get")
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == ["artist_name": "Borislav Slavov", "track_name": "I Want to Live",
                          "album_name": "Baldur's Gate 3 (Original Game Soundtrack)", "duration": "233"])
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Vespertine/1.3.5 (https://github.com/vespertineapp/Vespertine)")
        #expect(LRCLIBClient.userAgent(version: "2.0") == "Vespertine/2.0 (https://github.com/vespertineapp/Vespertine)")
    }

    @Test("No album and a length LRCLIB doesn't take leave those out; no artist means no request")
    func whatIsSent() throws {
        let noAlbum = try #require(LRCLIBQuery(track: song(album: nil, duration: 0)))
        let names = Set((URLComponents(url: noAlbum.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
        #expect(names == ["artist_name", "track_name"])
        #expect(LRCLIBQuery(track: song(duration: 4000))?.duration == nil)
        #expect(LRCLIBQuery(track: song(album: "  "))?.album == nil)
        // Without an artist the answer would be a guess: nothing is asked.
        #expect(LRCLIBQuery(track: song(artist: nil)) == nil)
        #expect(LRCLIBQuery(track: song(artist: " ")) == nil)
        #expect(LRCLIBQuery(track: song(title: "")) == nil)
    }

    // MARK: Answers

    @Test("Synced lyrics are taken before plain ones; plain ones when that's all there is; an instrumental has none")
    func answers() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced), .status(200, Self.plainOnly), .status(200, Self.instrumental)])
        let lrclib = client(fake, cache: cache)

        let synced = try #require(await lrclib.lyrics(for: song(title: "a"), enabled: true))
        #expect(synced.isSynced && synced.source == .online)
        #expect(synced.lines.map(\.time) == [17.12, 21.84])
        let plain = try #require(await lrclib.lyrics(for: song(title: "b"), enabled: true))
        #expect(!plain.isSynced && plain.lines.map(\.text) == ["Only words", "No times"])
        #expect(await lrclib.lyrics(for: song(title: "c"), enabled: true) == nil)
    }

    // MARK: The cache

    @Test("An answer is kept on disk: the same song isn't asked for again, not even by the next launch")
    func foundIsCached() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced), .status(200, Self.plainOnly)])
        let first = await client(fake, cache: cache).lyrics(for: song(), enabled: true)
        #expect(first?.isSynced == true)

        let fresh = client(fake, cache: cache)
        #expect(await fresh.lyrics(for: song(), enabled: true) == first)
        // The same song with its length rounded the same way is the same song.
        #expect(await fresh.lyrics(for: song(duration: 233.2), enabled: true) == first)
        #expect(fake.requests.count == 1)
        // An instrumental is kept too: it won't have words next time either.
        let silent = FakeLRCLIB([.status(200, Self.instrumental)])
        _ = await client(silent, cache: cache).lyrics(for: song(title: "Instrumental"), enabled: true)
        _ = await client(silent, cache: cache).lyrics(for: song(title: "Instrumental"), enabled: true)
        #expect(silent.requests.count == 1)
    }

    @Test("Not found is kept for a week, then asked again (LRCLIB adds songs it was asked for)")
    func notFoundExpires() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let clock = Clock()
        let fake = FakeLRCLIB([.status(404, Self.notFound), .status(200, Self.synced)])
        let lrclib = client(fake, cache: cache, clock: clock)
        #expect(await lrclib.lyrics(for: song(), enabled: true) == nil)
        clock.advance(6 * 86_400)
        #expect(await lrclib.lyrics(for: song(), enabled: true) == nil)
        #expect(fake.requests.count == 1)
        clock.advance(2 * 86_400)
        #expect(await lrclib.lyrics(for: song(), enabled: true)?.isSynced == true)
        #expect(fake.requests.count == 2)
    }

    @Test("A failure isn't kept: an error from the server or the network is asked again next time")
    func failuresAreNotCached() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let clock = Clock()
        let fake = FakeLRCLIB([.status(500, ""), .fail(URLError(.notConnectedToInternet)), .status(200, "not json"),
                               .status(200, Self.synced)])
        let lrclib = client(fake, cache: cache, clock: clock)
        for _ in 0..<3 {
            #expect(await lrclib.lyrics(for: song(), enabled: true) == nil)
            clock.advance(60)
        }
        #expect(await lrclib.lyrics(for: song(), enabled: true)?.isSynced == true)
        #expect(fake.requests.count == 4)
    }

    @Test("Too many requests: LRCLIB isn't asked again until the time it gave")
    func tooManyRequestsWaits() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let clock = Clock()
        let fake = FakeLRCLIB([.status(429, ""), .status(200, Self.synced)])
        let lrclib = client(fake, cache: cache, clock: clock)
        #expect(await lrclib.lyrics(for: song(), enabled: true) == nil)
        #expect(await lrclib.lyrics(for: song(title: "other"), enabled: true) == nil)
        #expect(fake.requests.count == 1)
        clock.advance(LRCLIBClient.defaultBackOff + 1)
        #expect(await lrclib.lyrics(for: song(), enabled: true) != nil)
        #expect(fake.requests.count == 2)
    }

    @Test("A server that doesn't answer gives up within the time allowed, with nothing kept")
    func timeout() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.hang])
        let start = Date()
        // The server answers after an hour, with lyrics: nil, and nothing kept, can only come from the client's own
        // 0.3 s deadline. The clock is a hang detector only: on a 3-core CI Mac the rest of the package's tests can hold
        // Swift's shared threads for over a minute before this test gets a turn back after the deadline has fired
        // (12.9 s and 62.8 s were seen), so the bound sits far below the server's hour.
        #expect(await client(fake, cache: cache, timeout: 0.3).lyrics(for: song(), enabled: true) == nil)
        #expect(Date().timeIntervalSince(start) < 900, "a hang detector, not a latency bound")
        #expect(fake.requests.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).isEmpty)
    }

    @Test("The cache keeps to its number of files: the oldest answers go first, the new one and other files stay")
    func cacheKeepsToItsFileLimit() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let oldest = try seed(cache, title: "a", age: 100)
        let older = try seed(cache, title: "b", age: 200)
        let newer = try seed(cache, title: "c", age: 300)
        // Not the client's: never counted or removed.
        try Data("x".utf8).write(to: cache.appendingPathComponent("notes.txt"))

        let fake = FakeLRCLIB([.status(200, Self.synced)])
        let lrclib = client(fake, cache: cache, maxFiles: 2)
        #expect(await lrclib.lyrics(for: song(title: "d"), enabled: true)?.isSynced == true)
        let fresh = try #require(LRCLIBQuery(track: song(title: "d"))).cacheName
        #expect(try kept(cache) == [newer.lastPathComponent, fresh, "notes.txt"])
        #expect(!FileManager.default.fileExists(atPath: oldest.path) && !FileManager.default.fileExists(atPath: older.path))
    }

    @Test("The cache keeps to its size: the oldest answers go until the folder is under it")
    func cacheKeepsToItsSize() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        try seed(cache, title: "a", age: 100, bytes: 400)
        try seed(cache, title: "b", age: 200, bytes: 400)
        let c = try seed(cache, title: "c", age: 300, bytes: 400)

        let fake = FakeLRCLIB([.status(200, Self.plainOnly)])
        let lrclib = client(fake, cache: cache, maxBytes: 700)
        #expect(await lrclib.lyrics(for: song(title: "d"), enabled: true) != nil)
        let fresh = try #require(LRCLIBQuery(track: song(title: "d"))).cacheName
        #expect(try kept(cache) == [c.lastPathComponent, fresh])
        let total = try kept(cache).reduce(0) { sum, name in
            sum + ((try? cache.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        #expect(total <= 700)
    }

    @Test("An answer shown from the cache counts as recent, so the songs played most stay when it's full")
    func cacheKeepsWhatIsPlayed() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = try seed(cache, title: "a", age: 100)
        let b = try seed(cache, title: "b", age: 200)

        let fake = FakeLRCLIB([.status(200, Self.synced)])
        let lrclib = client(fake, cache: cache, maxFiles: 2)
        // "a" is the oldest, but it's played again: shown from the cache, not asked for.
        #expect(await lrclib.lyrics(for: song(title: "a"), enabled: true)?.lines.first?.text == "words of a")
        #expect(fake.requests.isEmpty)
        _ = await lrclib.lyrics(for: song(title: "c"), enabled: true)
        let fresh = try #require(LRCLIBQuery(track: song(title: "c"))).cacheName
        #expect(try kept(cache) == [a.lastPathComponent, fresh])
        #expect(!FileManager.default.fileExists(atPath: b.path))
    }

    @Test("The default limits: 5,000 answers and 50 MB")
    func defaultLimits() {
        #expect(LRCLIBClient.defaultMaxFiles == 5_000)
        #expect(LRCLIBClient.defaultMaxBytes == 50 * 1_024 * 1_024)
    }

    @Test("A cache file that can't be read is asked again, not trusted")
    func damagedCacheFile() async throws {
        let cache = try folder()
        defer { try? FileManager.default.removeItem(at: cache) }
        let fake = FakeLRCLIB([.status(200, Self.synced), .status(200, Self.synced)])
        _ = await client(fake, cache: cache).lyrics(for: song(), enabled: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: cache.path) {
            try Data("{".utf8).write(to: cache.appendingPathComponent(name))
        }
        #expect(await client(fake, cache: cache).lyrics(for: song(), enabled: true)?.isSynced == true)
        #expect(fake.requests.count == 2)
    }
}
