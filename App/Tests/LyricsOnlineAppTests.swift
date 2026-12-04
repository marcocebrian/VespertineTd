import Foundation
import VespertineLibrary
import Testing
@testable import Vespertine

/// Fetching lyrics from LRCLIB is off until switched on, and while it's off the lyrics of the song playing are read
/// without a single request.
@Suite("Lyrics from LRCLIB in the app", .serialized) @MainActor
struct LyricsOnlineAppTests {
    /// Counts what would have gone to LRCLIB, and answers with one synced line.
    private nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var requests: Int { lock.withLock { count } }
        var transport: LRCLIBClient.Transport {
            { [self] request in
                lock.withLock { count += 1 }
                let body = #"{"id":7,"instrumental":false,"plainLyrics":"la","syncedLyrics":"[00:01.00] la"}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    private func scratch() throws -> (root: URL, defaults: UserDefaults, suite: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-lyrics-online-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("defaults.plist").path
        return (root, try #require(UserDefaults(suiteName: suite)), suite)
    }

    /// Waits for the lyrics of `track` to be read: the state stops being `.reading` and, when `until` says so, matches.
    private func settled(_ lyrics: NowPlayingLyrics, _ track: Track, until done: (NowPlayingLyrics.State) -> Bool = { _ in true }) async {
        for _ in 0..<200 {
            let state = lyrics.state(for: track)
            if state != .reading, done(state) { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("The switch is off on a fresh install and is kept once switched on")
    func offByDefault() throws {
        let (root, defaults, suite) = try scratch()
        defer { defaults.removePersistentDomain(forName: suite); removeScratch(root) }
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        #expect(!settings.fetchLyricsOnline)
        #expect(defaults.object(forKey: "fetchLyricsOnline") as? Bool == false)
        settings.fetchLyricsOnline = true
        #expect(AppSettings(defaults: defaults, dataDirectory: root).fetchLyricsOnline)
    }

    @Test("Off, a song without lyrics has none and LRCLIB isn't asked; on, it's asked once and its lyrics are shown")
    func nowPlayingFollowsTheSwitch() async throws {
        let (root, defaults, suite) = try scratch()
        defer { defaults.removePersistentDomain(forName: suite); removeScratch(root) }
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("library"), automaticScanning: { false })
        let counter = Counter()
        let lrclib = LRCLIBClient(cacheDirectory: root.appendingPathComponent("Online Lyrics"), version: "test",
                                  transport: counter.transport)
        let song = Track.transient(location: "test://lyrics/1", title: "A Song", artist: "An Artist", album: "An Album", duration: 200)
        let lyrics = NowPlayingLyrics()

        lyrics.read(song, library: library, online: lrclib, fetchOnline: false)
        await settled(lyrics, song)
        #expect(lyrics.state(for: song) == NowPlayingLyrics.State.none)
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.requests == 0)

        lyrics.read(song, library: library, online: lrclib, fetchOnline: true)
        await settled(lyrics, song) { $0 != .none }
        #expect(lyrics.lyrics(for: song)?.source == .online)
        #expect(counter.requests == 1)

        // Switched off again: the lyrics LRCLIB gave are gone, and nothing more is asked.
        lyrics.read(song, library: library, online: lrclib, fetchOnline: false)
        await settled(lyrics, song) { $0 == .none }
        #expect(lyrics.state(for: song) == NowPlayingLyrics.State.none)
        #expect(counter.requests == 1)
    }
}
