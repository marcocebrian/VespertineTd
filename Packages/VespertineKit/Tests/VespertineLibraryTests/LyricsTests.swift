//
// Vespertine: lyrics: LRC parsing, the line at a time, the .lrc beside a file.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineLibrary

@Suite struct LRCParserTests {
    private func times(_ lyrics: Lyrics?) -> [TimeInterval?] { lyrics?.lines.map(\.time) ?? [] }
    private func texts(_ lyrics: Lyrics?) -> [String] { lyrics?.lines.map(\.text) ?? [] }

    @Test func timeStampsInEveryCommonForm() throws {
        let lyrics = try #require(Lyrics.parse("""
            [00:01.5]a tenth
            [00:02.25]hundredths
            [00:03.125]thousandths
            [00:04]whole seconds
            [01:05:50]colon before the hundredths
            [125:00.00]past a hundred minutes
            """))
        #expect(lyrics.isSynced)
        #expect(times(lyrics) == [1.5, 2.25, 3.125, 4, 65.5, 7500])
        #expect(texts(lyrics) == ["a tenth", "hundredths", "thousandths", "whole seconds", "colon before the hundredths", "past a hundred minutes"])
    }

    @Test func linesComeOutInTimeOrder() throws {
        let lyrics = try #require(Lyrics.parse("[00:20.00]second\n[00:10.00]first\n[00:30.00]third"))
        #expect(texts(lyrics) == ["first", "second", "third"])
    }

    @Test func severalStampsOnOneLineRepeatIt() throws {
        let lyrics = try #require(Lyrics.parse("""
            [00:10.00]verse
            [00:20.00][01:20.00] [02:20.00]chorus
            [01:00.00]bridge
            """))
        #expect(times(lyrics) == [10, 20, 60, 80, 140])
        #expect(texts(lyrics) == ["verse", "chorus", "bridge", "chorus", "chorus"])
    }

    @Test func equalTimesKeepTheirOrder() throws {
        // A translation under each line, as many Chinese and Japanese LRC files carry it.
        let lyrics = try #require(Lyrics.parse("[00:05.00]原文\n[00:05.00]translation\n[00:09.00]next"))
        #expect(texts(lyrics) == ["原文", "translation", "next"])
    }

    @Test func offsetMovesEveryLine() throws {
        // A positive offset shows the lyrics sooner.
        let sooner = try #require(Lyrics.parse("[offset:+500]\n[00:10.00]a\n[00:00.20]b"))
        #expect(times(sooner) == [0, 9.5])
        let later = try #require(Lyrics.parse("[00:10.00]a\n[offset:-1250]"))
        #expect(times(later) == [11.25])
        // An offset that isn't a number is ignored.
        let ignored = try #require(Lyrics.parse("[offset:soon]\n[00:10.00]a"))
        #expect(times(ignored) == [10])
    }

    @Test func tagsAreNotLines() throws {
        let lyrics = try #require(Lyrics.parse("""
            [ti:Song]
            [ar:Artist]
            [al:Album]
            [by:someone]
            [length: 03:30]
            [re:Some Editor]
            [ve:1.0]
            [00:01.00]only line
            """))
        #expect(texts(lyrics) == ["only line"])
    }

    @Test func malformedLinesAreSkipped() throws {
        let lyrics = try #require(Lyrics.parse("""
            [00:01.00]good
            [0a:02.00]letters in the minutes
            [00:75.00]seconds past 59
            [00:03.00 no closing bracket
            [:04.00]no minutes
            [00:]no seconds
            [00:05.]dot without digits
            plain text in a synced file
            [00:06.00]also good
            """))
        #expect(texts(lyrics) == ["good", "also good"])
        #expect(times(lyrics) == [1, 6])
    }

    @Test func blankStampedLinesAreKeptAsPauses() throws {
        let lyrics = try #require(Lyrics.parse("[00:01.00]sing\n[00:04.00]\n[00:09.00]again"))
        #expect(texts(lyrics) == ["sing", "", "again"])
    }

    @Test func wordStampsOfEnhancedLRCAreRemoved() throws {
        let lyrics = try #require(Lyrics.parse("[00:01.00]<00:01.00>Hello <00:01.50>there <00:02.10>"))
        #expect(texts(lyrics) == ["Hello there"])
    }

    @Test func lineEndingsByteOrderMarkAndSpaces() throws {
        let lyrics = try #require(Lyrics.parse("\u{FEFF}[00:01.00]  one  \r\n[00:02.00]two\r[00:03.00]three\n"))
        #expect(texts(lyrics) == ["one", "two", "three"])
    }

    @Test func textWithoutStampsIsPlain() throws {
        let lyrics = try #require(Lyrics.parse("First line\nSecond line\n\nNext verse\n"))
        #expect(!lyrics.isSynced)
        #expect(texts(lyrics) == ["First line", "Second line", "", "Next verse"])
        #expect(times(lyrics) == [nil, nil, nil, nil])
        // Square brackets in plain lyrics ("[Chorus]") aren't time stamps.
        let marked = try #require(Lyrics.parse("[Chorus]\nLa la la"))
        #expect(!marked.isSynced)
        #expect(texts(marked) == ["[Chorus]", "La la la"])
    }

    @Test func onlyTagsIsNoLyrics() {
        #expect(Lyrics.parse("[ti:Song]\n[ar:Artist]\n") == nil)
        #expect(Lyrics.parse("") == nil)
        #expect(Lyrics.parse(" \n\n  \n") == nil)
    }

    @Test func plainLyricsLoseOuterBlankLines() throws {
        let lyrics = try #require(Lyrics.parse("\n\n  Words  \n\n"))
        #expect(texts(lyrics) == ["Words"])
    }

    @Test func syncedLyricsAsLRCLIBSendsThem() throws {
        // A space after each stamp, an empty stamped line for the intro, a line ending at the end.
        let lyrics = try #require(Lyrics.parse("[00:00.00] \n[00:17.12] I feel your breath upon my neck\n[00:21.84] A soft caress\n"))
        #expect(lyrics.isSynced)
        #expect(times(lyrics) == [0, 17.12, 21.84])
        #expect(texts(lyrics) == ["", "I feel your breath upon my neck", "A soft caress"])
    }

    @Test func offsetMovesRepeatedLinesToo() throws {
        let lyrics = try #require(Lyrics.parse("[offset:-500]\n[00:01.00][00:30.00]chorus\n[00:10.00]verse"))
        #expect(times(lyrics) == [1.5, 10.5, 30.5])
        #expect(texts(lyrics) == ["chorus", "verse", "chorus"])
    }

    @Test func tagsInCapitalsAreStillTags() throws {
        let lyrics = try #require(Lyrics.parse("[AR:Artist]\n[Offset:+1000]\n[00:05.00]line"))
        #expect(texts(lyrics) == ["line"])
        #expect(times(lyrics) == [4])
    }
}

@Suite struct LyricsTimingTests {
    private let lyrics = Lyrics.parse("[00:10.00]a\n[00:20.00]b\n[00:20.00]b2\n[00:30.00]c")!

    @Test func lineAtATime() {
        #expect(lyrics.lineIndex(at: 0) == nil)
        #expect(lyrics.lineIndex(at: 9.99) == nil)
        #expect(lyrics.lineIndex(at: 10) == 0)
        #expect(lyrics.lineIndex(at: 15) == 0)
        // Two lines at one time: the last of them, so a translation lights up with its line rather than before it.
        #expect(lyrics.lineIndex(at: 20) == 2)
        #expect(lyrics.lineIndex(at: 29) == 2)
        #expect(lyrics.lineIndex(at: 300) == 3)
    }

    @Test func plainLyricsHaveNoCurrentLine() throws {
        let plain = try #require(Lyrics.parse("a\nb"))
        #expect(plain.lineIndex(at: 5) == nil)
    }

    @Test func firstLineOfAGroup() {
        #expect(lyrics.groupStart(of: 2) == 1)
        #expect(lyrics.groupStart(of: 1) == 1)
        #expect(lyrics.groupStart(of: 0) == 0)
    }
}

@Suite struct LyricsSourceTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func sidecarSharesTheBaseName() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = dir.appendingPathComponent("01 Song.flac")
        try Data().write(to: song)
        #expect(Lyrics.sidecar(near: song) == nil)
        try "[00:01.00]hi".write(to: dir.appendingPathComponent("01 Song.lrc"), atomically: true, encoding: .utf8)
        #expect(Lyrics.sidecar(near: song) == dir.appendingPathComponent("01 Song.lrc"))
    }

    @Test func sidecarInCapitals() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = dir.appendingPathComponent("Song.flac")
        try "[00:01.00]hi".write(to: dir.appendingPathComponent("Song.LRC"), atomically: true, encoding: .utf8)
        #expect(Lyrics.sidecar(near: song)?.lastPathComponent.lowercased() == "song.lrc")
    }

    @Test func sidecarTextInOtherEncodings() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gb = dir.appendingPathComponent("gb.lrc")
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        try #require("[00:01.00]月亮代表我的心".data(using: gbEncoding)).write(to: gb)
        #expect(Lyrics.read(gb)?.lines.first?.text == "月亮代表我的心")

        let utf16 = dir.appendingPathComponent("utf16.lrc")
        try #require("[00:01.00]Grüße".data(using: .utf16)).write(to: utf16)
        #expect(Lyrics.read(utf16)?.lines.first?.text == "Grüße")
    }

    @Test func textSidecarSharesTheBaseName() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = dir.appendingPathComponent("01 Song.flac")
        try Data().write(to: song)
        #expect(Lyrics.textSidecar(near: song) == nil)
        try "words".write(to: dir.appendingPathComponent("01 Song.TXT"), atomically: true, encoding: .utf8)
        #expect(Lyrics.textSidecar(near: song)?.lastPathComponent.lowercased() == "01 song.txt")
        // The .lrc is still only a .lrc.
        #expect(Lyrics.sidecar(near: song) == nil)
    }

    /// The order: a file beside the song wins over the tag (it was put there on purpose), and synced beats plain
    /// within each: a synced .lrc, a synced .txt, a plain .lrc, a plain .txt, then the tag's synced lyrics, then its
    /// plain ones. LRCLIB (when switched on) only when there are none of these: see LRCLIBTests.
    @Test func whichLyricsWin() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = dir.appendingPathComponent("Song.flac")
        try Data().write(to: song)
        let lrc = dir.appendingPathComponent("Song.lrc"), txt = dir.appendingPathComponent("Song.txt")

        // Plain embedded lyrics and nothing beside the file: the embedded ones.
        var found = Lyrics.find(embedded: "plain words", file: song)
        #expect(found?.source == .embedded)
        #expect(found?.isSynced == false)

        // LRC text inside the tag is synced.
        found = Lyrics.find(embedded: "[00:01.00]synced words", file: song)
        #expect(found?.source == .embedded)
        #expect(found?.isSynced == true)

        // A synced .lrc beside the file beats the tag's lyrics, synced or plain.
        try "[00:02.00]from the file".write(to: lrc, atomically: true, encoding: .utf8)
        found = Lyrics.find(embedded: "plain words", file: song)
        #expect(found?.source == .sidecar)
        #expect(found?.lines.first?.text == "from the file")
        found = Lyrics.find(embedded: "[00:01.00]synced words", file: song)
        #expect(found?.source == .sidecar)
        #expect(found?.lines.first?.text == "from the file")

        // A .lrc without time stamps still beats the tag, even synced lyrics in it, and is used when there are none.
        try "just words".write(to: lrc, atomically: true, encoding: .utf8)
        #expect(Lyrics.find(embedded: "plain words", file: song)?.lines.first?.text == "just words")
        found = Lyrics.find(embedded: "[00:01.00]synced words", file: song)
        #expect(found?.source == .sidecar)
        #expect(found?.lines.first?.text == "just words")
        #expect(Lyrics.find(embedded: nil, file: song)?.source == .sidecar)
        #expect(Lyrics.find(embedded: "  ", file: song)?.source == .sidecar)

        // A plain .txt beside the file: after a plain .lrc, before the tag's lyrics, synced or plain.
        try "words from the txt".write(to: txt, atomically: true, encoding: .utf8)
        #expect(Lyrics.find(embedded: "plain words", file: song)?.lines.first?.text == "just words")
        try FileManager.default.removeItem(at: lrc)
        found = Lyrics.find(embedded: "plain words", file: song)
        #expect(found?.source == .sidecar)
        #expect(found?.lines.first?.text == "words from the txt")
        found = Lyrics.find(embedded: "[00:01.00]synced words", file: song)
        #expect(found?.source == .sidecar)
        #expect(found?.lines.first?.text == "words from the txt")

        // A synced .lrc beats a .txt that has time stamps too, and a synced .txt beats a plain .lrc.
        try "[00:03.00]timed txt".write(to: txt, atomically: true, encoding: .utf8)
        try "[00:04.00]timed lrc".write(to: lrc, atomically: true, encoding: .utf8)
        #expect(Lyrics.find(embedded: nil, file: song)?.lines.first?.text == "timed lrc")
        #expect(Lyrics.find(embedded: "[00:01.00]synced words", file: song)?.lines.first?.text == "timed lrc")
        try "plain lrc".write(to: lrc, atomically: true, encoding: .utf8)
        #expect(Lyrics.find(embedded: nil, file: song)?.lines.first?.text == "timed txt")
        #expect(Lyrics.find(embedded: "[00:01.00]synced words", file: song)?.lines.first?.text == "timed txt")

        // Only once there's nothing beside the file does the tag speak.
        try FileManager.default.removeItem(at: lrc)
        try FileManager.default.removeItem(at: txt)
        #expect(Lyrics.find(embedded: "[00:01.00]synced words", file: song)?.source == .embedded)
    }

    @Test func emptySidecarsAreNoLyrics() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = dir.appendingPathComponent("Song.flac")
        try "[ti:Song]\n".write(to: dir.appendingPathComponent("Song.lrc"), atomically: true, encoding: .utf8)
        try "\n\n".write(to: dir.appendingPathComponent("Song.txt"), atomically: true, encoding: .utf8)
        #expect(Lyrics.find(embedded: "plain words", file: song)?.source == .embedded)
        #expect(Lyrics.find(embedded: nil, file: song) == nil)
    }

    @Test func nothingAnywhere() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Lyrics.find(embedded: nil, file: dir.appendingPathComponent("Song.flac")) == nil)
        #expect(Lyrics.find(embedded: nil, file: nil) == nil)
    }

    @Test func oversizedSidecarIsIgnored() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("big.lrc")
        try Data(repeating: 0x61, count: Lyrics.sidecarSizeLimit + 1).write(to: big)
        #expect(Lyrics.read(big) == nil)
    }

    @Test func whichFilesCanHaveASidecar() {
        func track(_ path: String, cue: Int64? = nil) -> Track {
            var t = Track.stub(path: path)
            t.cueStartFrame = cue
            return t
        }
        #expect(Lyrics.sidecarOwner(for: track("/m/a/Song.flac")) == URL(fileURLWithPath: "/m/a/Song.flac"))
        // One of the songs of a CUE sheet: a .lrc of the image's name would be the whole disc.
        #expect(Lyrics.sidecarOwner(for: track("/m/a/Image.flac", cue: 0)) == nil)
        // An SACD or DVD image, a streamed song, a control app's song.
        #expect(Lyrics.sidecarOwner(for: track("/m/a/Disc.iso")) == nil)
        #expect(Lyrics.sidecarOwner(for: track("")) == nil)
    }
}
