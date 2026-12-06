import Foundation
import Testing
import VespertineLibrary
import VespertineRemoteProtocol
@testable import Vespertine

/// The phone's Lyrics view asks the Mac for a song's lyrics: the Mac answers with what its own Lyrics window would show,
/// asks LRCLIB only when that is switched on here, and says when the song isn't in the library.
@Suite("Lyrics for the remote", .serialized) @MainActor
struct RemoteLyricsAppTests {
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

    private func lrclib(_ counter: Counter) -> (LRCLIBClient, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-remote-lyrics-\(UUID())")
        return (LRCLIBClient(cacheDirectory: root.appendingPathComponent("Online Lyrics"), version: "test", transport: counter.transport), root)
    }

    @Test("A song's tag lyrics go to the phone line by line, with their times")
    func tagLyrics() async throws {
        let counter = Counter()
        let (online, root) = lrclib(counter)
        defer { removeScratch(root) }
        var song = Track.transient(location: "test://remote-lyrics/1", title: "A Song", artist: "An Artist", duration: 200)
        song.lyrics = "[00:01.00]First\n[00:05.50]\n[00:09.00]Second"
        let reply = await RemoteBridge.lyrics(of: song, online: online, fetchOnline: true)
        #expect(reply == .lyrics(RemoteLyrics(lines: [.init(time: 1, text: "First"), .init(time: 5.5, text: ""), .init(time: 9, text: "Second")], online: false)))
        #expect(counter.requests == 0, "a song with lyrics of its own never asks LRCLIB")
    }

    @Test("Plain lyrics go without times")
    func plainLyrics() async throws {
        let (online, root) = lrclib(Counter())
        defer { removeScratch(root) }
        var song = Track.transient(location: "test://remote-lyrics/2", title: "A Song")
        song.lyrics = "Verse one\n\nVerse two"
        let reply = await RemoteBridge.lyrics(of: song, online: online, fetchOnline: false)
        #expect(reply == .lyrics(RemoteLyrics(lines: [.init(time: nil, text: "Verse one"), .init(time: nil, text: ""), .init(time: nil, text: "Verse two")], online: false)))
    }

    @Test("Off, a song without lyrics has none and LRCLIB isn't asked; on, LRCLIB's lyrics go, marked as LRCLIB's")
    func followsTheSwitch() async throws {
        let counter = Counter()
        let (online, root) = lrclib(counter)
        defer { removeScratch(root) }
        let song = Track.transient(location: "test://remote-lyrics/3", title: "A Song", artist: "An Artist", album: "An Album", duration: 200)
        #expect(await RemoteBridge.lyrics(of: song, online: online, fetchOnline: false) == .lyrics(nil))
        #expect(counter.requests == 0)
        #expect(await RemoteBridge.lyrics(of: song, online: online, fetchOnline: true) == .lyrics(RemoteLyrics(lines: [.init(time: 1, text: "la")], online: true)))
        #expect(counter.requests == 1)
    }

    @Test("A song the library doesn't have is refused in words")
    func unknownSong() async {
        guard case .failed(let reason) = await RemoteBridge.lyrics(of: nil, online: lrclib(Counter()).0, fetchOnline: false) else {
            Issue.record("an unknown song wasn't refused"); return
        }
        #expect(!reason.isEmpty)
    }
}
