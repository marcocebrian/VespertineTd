//
// Vespertine Remote: a song's lyrics as the Mac sends them to a phone, and what the phone's Lyrics view works out from them.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertineRemoteClient
@testable import VespertineRemoteProtocol

private func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try RemoteProtocol.encoder().encode(value), as: UTF8.self)
}

private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try RemoteProtocol.decoder().decode(T.self, from: RemoteProtocol.encoder().encode(value))
}

/// Synced lyrics with a pause, and a translation under one line (two lines at one time).
private let synced = RemoteLyrics(lines: [
    .init(time: 12.5, text: "First line"),
    .init(time: 18, text: ""),
    .init(time: 24, text: "Second line"),
    .init(time: 24, text: "Zweite Zeile"),
    .init(time: 30, text: "Third line"),
], online: false)

private let plain = RemoteLyrics(lines: [.init(time: nil, text: "Verse one"), .init(time: nil, text: ""), .init(time: nil, text: "Verse two")], online: true)

@Suite struct RemoteLyricsWire {
    @Test func theCommandKeepsItsShape() throws {
        // The web remote and the command-line remote write commands by hand: the shape is part of the protocol.
        #expect(try json(RemoteCommand.lyrics(id: 42)) == #"{"lyrics":{"id":42}}"#)
        let decoded = try RemoteProtocol.decoder().decode(ClientMessage.self, from: Data(#"{"id":9,"command":{"lyrics":{"id":42}}}"#.utf8))
        #expect(decoded == ClientMessage(id: 9, command: .lyrics(id: 42)))
    }

    @Test func lyricsAndNoLyricsRoundTrip() throws {
        for message: ServerMessage in [.reply(id: 1, result: .lyrics(synced)), .reply(id: 2, result: .lyrics(plain)), .reply(id: 3, result: .lyrics(nil))] {
            #expect(try roundTrip(message) == message)
        }
        // A plain line has no time on the wire; a song without lyrics is an empty answer, not a failure.
        #expect(try json(RemoteLyrics.Line(time: nil, text: "Verse")) == #"{"text":"Verse"}"#)
        #expect(try json(RemoteReply.lyrics(nil)) == #"{"lyrics":{}}"#)
    }
}

@Suite struct RemoteLyricsTiming {
    @Test func syncedOrPlain() {
        #expect(synced.isSynced)
        #expect(!plain.isSynced)
        #expect(!RemoteLyrics(lines: [], online: false).isSynced)
    }

    @Test func theLineBeingSungIsTheLastThatHasStarted() {
        #expect(synced.lineIndex(at: 0) == nil, "before the first line")
        #expect(synced.lineIndex(at: 12.5) == 0)
        #expect(synced.lineIndex(at: 17.9) == 0)
        #expect(synced.lineIndex(at: 18) == 1)
        // Two lines at one time: the last of them, and the group starts at the first.
        #expect(synced.lineIndex(at: 25) == 3)
        #expect(synced.groupStart(of: 3) == 2)
        #expect(synced.groupStart(of: 2) == 2)
        #expect(synced.groupStart(of: 0) == 0)
        #expect(synced.lineIndex(at: 400) == 4)
        #expect(plain.lineIndex(at: 10) == nil, "plain lyrics have no line being sung")
    }

    @Test func aPauseIsCountedOutUntilTheNextLine() {
        // The pause at 18 s lasts until the next line at 24 s.
        #expect(synced.pauseProgress(of: 1, at: 18, duration: 200) == 0)
        #expect(synced.pauseProgress(of: 1, at: 21, duration: 200) == 0.5)
        #expect(synced.pauseProgress(of: 1, at: 30, duration: 200) == 1)
        #expect(synced.pauseProgress(of: 0, at: 13, duration: 200) == nil, "a line with words isn't a pause")
        // A pause at the end lasts until the song does.
        let ending = RemoteLyrics(lines: [.init(time: 10, text: "Words"), .init(time: 100, text: "")], online: false)
        #expect(ending.pauseProgress(of: 1, at: 150, duration: 200) == 0.5)
    }

    @Test func plainLyricsScrollAsFarDownAsTheSongIsThrough() {
        #expect(plain.plainLine(at: 0, duration: 300) == 0)
        #expect(plain.plainLine(at: 150, duration: 300) == 1)
        #expect(plain.plainLine(at: 300, duration: 300) == 2)
        #expect(plain.plainLine(at: 900, duration: 300) == 2)
        #expect(plain.plainLine(at: 100, duration: 0) == 0, "an unknown length stays at the top")
    }
}

@MainActor
@Suite struct DemoMacLyrics {
    private func opened() async throws -> DemoMac {
        let mac = DemoMac(name: "Demo", appVersion: "1.0", words: .english) { _, _ in Data([0x89, 0x50, 0x4E, 0x47]) }
        try await mac.open(timeout: .seconds(1))
        return mac
    }

    @Test func theSongPlayingAtFirstHasSyncedLyricsAndTheNextPlainOnes() async throws {
        let mac = try await opened()
        defer { mac.close() }
        guard case .tracks(let first) = try await mac.request(.albumTracks(key: "demo-album-1"), timeout: .seconds(1)),
              let opening = first.first?.id, let second = first.dropFirst().first?.id else { Issue.record("no demo album"); return }
        guard case .lyrics(let lyrics?) = try await mac.request(.lyrics(id: opening), timeout: .seconds(1)) else { Issue.record("no lyrics"); return }
        #expect(lyrics.isSynced)
        #expect(lyrics.lines.count > 8)
        #expect(lyrics.lines.contains { $0.text.isEmpty }, "a pause, to show the dots")
        #expect(!lyrics.online)
        guard case .lyrics(let words?) = try await mac.request(.lyrics(id: second), timeout: .seconds(1)) else { Issue.record("no plain lyrics"); return }
        #expect(!words.isSynced)
    }

    @Test func aSongWithoutLyricsAnswersNoneAndAnUnknownSongFails() async throws {
        let mac = try await opened()
        defer { mac.close() }
        guard case .tracks(let songs) = try await mac.request(.albumTracks(key: "demo-album-2"), timeout: .seconds(1)), let id = songs.first?.id else {
            Issue.record("no demo album"); return
        }
        #expect(try await mac.request(.lyrics(id: id), timeout: .seconds(1)) == .lyrics(nil))
        guard case .failed = try await mac.request(.lyrics(id: 999_999), timeout: .seconds(1)) else { Issue.record("an unknown song had lyrics"); return }
    }
}
