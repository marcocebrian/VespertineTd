//
// Vespertine Remote: the song's lyrics, asked of the Mac and shown big over a blur of its cover, as the Mac's Lyrics window
// shows them.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertineRemoteClient
import VespertineRemoteProtocol
@testable import VespertineRemote

@MainActor
@Suite struct NowPlayingLyricsTests {
    private func connected() async throws -> RemoteSession {
        let mac = DemoMac(name: "Demo", appVersion: "1.0", words: .english) { _, _ in nil }
        let pairing = SavedPairing(serverID: DemoMac.serverID, name: "Demo", device: "demo", key: Data())
        let session = RemoteSession(pairing: pairing, clientName: "Test phone") { mac }
        session.connect()
        for _ in 0..<100 where !session.isConnected { try await Task.sleep(for: .milliseconds(50)) }
        try #require(session.isConnected)
        return session
    }

    private func settled(_ lyrics: NowPlayingLyrics, _ track: TrackSummary) async {
        for _ in 0..<100 where lyrics.state(for: track) == .reading { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func demoSongs(_ session: RemoteSession, album: String) async throws -> [TrackSummary] {
        guard case .tracks(let items) = await session.send(.albumTracks(key: album)) else { throw CancellationError() }
        return items
    }

    @Test func whatTheMacAnswersIsWhatIsShown() {
        let words = RemoteLyrics(lines: [.init(time: 1, text: "la")], online: false)
        #expect(NowPlayingLyrics.lyrics(from: .lyrics(words)) == words)
        #expect(NowPlayingLyrics.lyrics(from: .lyrics(nil)) == nil)
        // A Mac from before lyrics (it doesn't know the command), or no answer at all: no lyrics, never an error.
        #expect(NowPlayingLyrics.lyrics(from: .failed(reason: "This Mac’s Vespertine doesn’t know that command.")) == nil)
        #expect(NowPlayingLyrics.lyrics(from: .ok) == nil)
    }

    @Test func aSongsLyricsAreAskedOnceAndASongWithoutHasNone() async throws {
        let session = try await connected()
        let first = try await demoSongs(session, album: "demo-album-1")
        let other = try #require(try await demoSongs(session, album: "demo-album-2").first)
        let opening = try #require(first.first)
        let lyrics = NowPlayingLyrics()
        #expect(lyrics.state(for: opening) == .reading, "nothing is shown before the Mac answers")
        lyrics.read(opening, session: session)
        await settled(lyrics, opening)
        guard case .found(let words) = lyrics.state(for: opening) else { Issue.record("no lyrics"); return }
        #expect(words.isSynced)
        #expect(lyrics.hasLyrics(opening))

        lyrics.read(other, session: session)
        await settled(lyrics, other)
        #expect(lyrics.state(for: other) == .none)
        #expect(!lyrics.hasLyrics(other))
    }

    @Test func aFileOutsideTheLibraryHasNoneWithoutAsking() {
        let file = TrackSummary(id: nil, title: "Opened File", artist: "", album: "", albumKey: "", duration: 100, trackNumber: nil, discNumber: nil,
                                format: "FLAC", artworkKey: nil, favorite: false)
        let lyrics = NowPlayingLyrics()
        #expect(lyrics.state(for: file) == .none)
    }
}

/// The sizes and shades of the Mac's Lyrics window, which the phone's Lyrics view keeps.
@MainActor
@Suite struct LyricsLookTests {
    @Test func theWordsAreSizedAsOnTheMac() {
        // About eighteen characters across the column, within what the height allows, from 20 to 46 points.
        #expect(LyricsLook.fontSize(width: 329, height: 600) == 20)
        #expect(LyricsLook.fontSize(width: 720, height: 900) == 40)
        #expect(LyricsLook.fontSize(width: 1200, height: 1000) == 46)
        #expect(LyricsLook.fontSize(width: 1200, height: 180) == 20)
    }

    @Test func linesFadeWithDistanceFromTheOneBeingSung() {
        #expect(LyricsLook.opacity(on: true, distance: 0) == 1)
        #expect(abs(LyricsLook.opacity(on: false, distance: 1) - 0.42) < 0.0001)
        #expect(abs(LyricsLook.opacity(on: false, distance: 2) - 0.35) < 0.0001)
        #expect(LyricsLook.opacity(on: false, distance: 20) == 0.14)
    }

    @Test func theWideLayoutPutsTheCoverBesideTheWords() {
        #expect(!LyricsLook.wide(width: 393, height: 852), "an iPhone upright: the song above the words")
        #expect(LyricsLook.wide(width: 1180, height: 820), "an iPad across: the cover beside them")
    }
}
