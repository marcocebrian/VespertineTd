//
// Vespertine: a song's lyrics: the file's own (plain, or LRC text in the tag), or a .lrc or .txt file beside it.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio

/// The words of a song, line by line. Synced lyrics (LRC) carry the time each line is sung; plain ones don't.
public struct Lyrics: Sendable, Hashable {
    /// The tag, a .lrc or .txt beside the file, or LRCLIB.
    public enum Source: String, Sendable { case embedded, sidecar, online }

    public struct Line: Sendable, Hashable {
        /// When the line starts, in seconds into the song (offset applied). nil in plain lyrics.
        public var time: TimeInterval?
        /// "" is a pause between lines in synced lyrics, a blank line between verses in plain ones.
        public var text: String

        public init(time: TimeInterval?, text: String) { self.time = time; self.text = text }
    }

    public var lines: [Line]
    public var source: Source

    public init(lines: [Line], source: Source) { self.lines = lines; self.source = source }

    public var isSynced: Bool { lines.first?.time != nil }

    /// The line being sung `time` seconds into the song: the last one that has started. With several lines at one time
    /// (a translation under each line) it's the last of them. nil before the first line and in plain lyrics.
    public func lineIndex(at time: TimeInterval) -> Int? {
        guard isSynced else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if (lines[mid].time ?? 0) <= time { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    /// The first of the lines that start at the same time as line `index`.
    public func groupStart(of index: Int) -> Int {
        var i = index
        while i > 0, lines[i - 1].time == lines[index].time { i -= 1 }
        return i
    }
}

// MARK: - LRC

public extension Lyrics {
    /// Reads lyrics text: LRC when any line has a time stamp ("[01:23.45]…"), otherwise plain lines. nil when there are
    /// no words at all.
    ///
    /// LRC as players write it: "[mm:ss]", "[mm:ss.x]" to "[mm:ss.xxx]" and "[mm:ss:xx]"; several stamps before one line
    /// (a chorus sung again); "[offset:±ms]" (positive shows the lines sooner); the ID tags ("[ar:…]", "[ti:…]") left
    /// out; the word stamps of enhanced LRC ("<00:01.50>") taken out of the text. In synced lyrics, a line without a
    /// stamp, or with one that can't be read, is left out.
    static func parse(_ text: String, source: Source = .embedded) -> Lyrics? {
        var timed: [(time: TimeInterval, order: Int, text: String)] = []
        var plain: [String] = []
        var offset: TimeInterval = 0
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for raw in body.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let tag = Self.tag(in: line) {
                if tag.key == "offset", let ms = Int(tag.value.trimmingCharacters(in: .whitespaces)) { offset = TimeInterval(ms) / 1000 }
                continue
            }
            let (stamps, rest) = Self.stamps(in: line)
            if stamps.isEmpty {
                plain.append(line)
            } else {
                let words = Self.removingWordStamps(rest).trimmingCharacters(in: .whitespaces)
                for stamp in stamps { timed.append((stamp, timed.count, words)) }
            }
        }
        if !timed.isEmpty {
            let lines = timed.sorted { ($0.time, $0.order) < ($1.time, $1.order) }
                .map { Line(time: max(0, $0.time - offset), text: $0.text) }
            return Lyrics(lines: lines, source: source)
        }
        guard let first = plain.firstIndex(where: { !$0.isEmpty }), let last = plain.lastIndex(where: { !$0.isEmpty }) else { return nil }
        return Lyrics(lines: plain[first...last].map { Line(time: nil, text: $0) }, source: source)
    }

    /// The ID tags of LRC. Only these: "[Chorus: Name]" in plain lyrics stays a line.
    private static let tagKeys: Set<String> = ["ar", "al", "ti", "au", "by", "length", "offset", "re", "tool", "ve", "la", "lang", "id", "#"]

    /// A whole line that is one ID tag, "[ar:Artist]".
    private static func tag(in line: String) -> (key: String, value: String)? {
        guard line.hasPrefix("["), line.hasSuffix("]"), let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[line.index(after: line.startIndex)..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard tagKeys.contains(key) else { return nil }
        return (key, String(line[line.index(after: colon)..<line.index(before: line.endIndex)]))
    }

    /// The time stamps at the start of a line and the text after them. A bracket that isn't a time stamp ends them.
    private static func stamps(in line: String) -> ([TimeInterval], Substring) {
        var stamps: [TimeInterval] = []
        var rest = Substring(line)
        while rest.first == "[", let close = rest.firstIndex(of: "]"), let time = Self.time(rest[rest.index(after: rest.startIndex)..<close]) {
            stamps.append(time)
            rest = rest[rest.index(after: close)...].drop(while: { $0 == " " || $0 == "\t" })
        }
        return (stamps, rest)
    }

    /// "mm:ss", "mm:ss.f", "mm:ss.ff", "mm:ss.fff", "mm:ss:ff". Seconds go to 59; minutes have no limit.
    static func time(_ stamp: Substring) -> TimeInterval? {
        let parts = stamp.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var secondsPart = parts[1], fraction: Substring?
        if parts.count == 3 {
            fraction = parts[2]
        } else if let dot = secondsPart.firstIndex(of: ".") {
            fraction = secondsPart[secondsPart.index(after: dot)...]
            secondsPart = secondsPart[..<dot]
        }
        func digits(_ s: Substring, max: Int) -> Bool { !s.isEmpty && s.count <= max && s.allSatisfy { $0.isASCII && $0.isNumber } }
        guard digits(parts[0], max: 4), digits(secondsPart, max: 2), let minutes = Int(parts[0]), let seconds = Int(secondsPart), seconds < 60 else { return nil }
        var time = TimeInterval(minutes * 60 + seconds)
        if let fraction {
            guard digits(fraction, max: 3), let value = Int(fraction) else { return nil }
            time += TimeInterval(value) / pow(10, TimeInterval(fraction.count))
        }
        return time
    }

    private static func removingWordStamps<S: StringProtocol>(_ text: S) -> String {
        String(text).replacingOccurrences(of: #"<\d+:\d{1,2}(?:[.:]\d{1,3})?>"#, with: "", options: .regularExpression)
    }
}

// MARK: - Where lyrics come from

public extension Lyrics {
    /// A .lrc beside a song is a few kilobytes; anything bigger isn't one.
    static let sidecarSizeLimit = 1 << 20

    /// The file whose .lrc beside it is the song's: nil for a song of a CUE sheet (a .lrc of the image's name would be
    /// the whole disc's), an SACD or DVD image, a streamed song and a control app's song.
    static func sidecarOwner(for track: Track) -> URL? {
        guard !track.filePath.isEmpty, track.cueStartFrame == nil else { return nil }
        let ext = track.fileURL.pathExtension.lowercased()
        guard !SourceInspector.discImageExtensions.contains(ext), !SourceInspector.dvdFolderExtensions.contains(ext) else { return nil }
        return track.fileURL
    }

    /// "Song.lrc" next to "Song.flac" (or "Song.LRC"), if there is one. Blocking: can wait on a share.
    static func sidecar(near file: URL) -> URL? { file.besideIt(withExtensions: ["lrc", "LRC", "Lrc"]) }

    /// "Song.txt" next to "Song.flac" (or "Song.TXT"): plain lyrics, or LRC under another name. Blocking.
    static func textSidecar(near file: URL) -> URL? { file.besideIt(withExtensions: ["txt", "TXT", "Txt"]) }

    /// Reads a .lrc or .txt file: UTF-8 or UTF-16 (with its byte order mark), else GB 18030 (most Chinese .lrc files), else
    /// Windows Latin 1. Blocking.
    static func read(_ url: URL) -> Lyrics? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= sidecarSizeLimit,
              let data = try? Data(contentsOf: url), let text = decode(data) else { return nil }
        return parse(text, source: .sidecar)
    }

    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let text = String(data: data, encoding: .utf8) { return text }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030) ?? String(data: data, encoding: .windowsCP1252)
    }

    /// The lyrics to show. A file beside the song wins over the tag (it was put there on purpose), and synced beats
    /// plain within each: a synced .lrc, a synced .txt, a plain .lrc, a plain .txt, then the tag's lyrics (synced or
    /// plain, it holds one or the other). Blocking: reads the folder of `file`.
    static func find(embedded: String?, file: URL?) -> Lyrics? {
        let lrc = file.flatMap(sidecar(near:)).flatMap(read)
        if let lrc, lrc.isSynced { return lrc }
        let txt = file.flatMap(textSidecar(near:)).flatMap(read)
        if let txt, txt.isSynced { return txt }
        return lrc ?? txt ?? embedded.flatMap { parse($0, source: .embedded) }
    }

    /// The lyrics of `track`, from its tag and the .lrc or .txt beside its file. The folder is read off the calling
    /// thread, and a share that doesn't answer within `timeout` leaves only the tag's lyrics.
    static func find(for track: Track, timeout: TimeInterval = 5) async -> Lyrics? {
        let embedded = track.lyrics
        guard let file = sidecarOwner(for: track) else { return find(embedded: embedded, file: nil) }
        return await NetworkVolume.blocking(timeout: timeout, otherwise: find(embedded: embedded, file: nil)) {
            find(embedded: embedded, file: file)
        }
    }

    /// The song's own lyrics (see `find(for:timeout:)`), else, only when `fetchOnline` (Settings › Playback › Lyrics),
    /// LRCLIB's. With the switch off LRCLIB isn't asked and what it answered before isn't shown.
    static func find(for track: Track, online: LRCLIBClient, fetchOnline: Bool, timeout: TimeInterval = 5) async -> Lyrics? {
        if let own = await find(for: track, timeout: timeout) { return own }
        guard fetchOnline, !Task.isCancelled else { return nil }
        return await online.lyrics(for: track, enabled: fetchOnline)
    }
}

private extension URL {
    /// The file of the same name with one of `extensions` beside this one, if there is one. Blocking.
    func besideIt(withExtensions extensions: [String]) -> URL? {
        let base = deletingPathExtension()
        for ext in extensions {
            let url = base.appendingPathExtension(ext)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue { return url }
        }
        return nil
    }
}
