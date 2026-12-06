//
// Vespertine: a song's lyrics as the Mac sends them to a remote (`RemoteCommand.lyrics`), and the arithmetic the phone's
// Lyrics view does with them: the line being sung, how far through a pause the song is, how far down plain lyrics to be.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

/// The words of a song, line by line, as the Mac found them (its tag, a .lrc or .txt beside the file, or LRCLIB when that is
/// switched on in the Mac's settings). Synced lyrics carry the time each line is sung; plain ones don't.
public struct RemoteLyrics: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        /// When the line starts, in seconds into the song. nil in plain lyrics.
        public var time: Double?
        /// "" is a pause between lines in synced lyrics, a blank line between verses in plain ones.
        public var text: String

        public init(time: Double?, text: String) {
            self.time = time
            self.text = text
        }
    }

    public var lines: [Line]
    /// The lyrics came from LRCLIB, which a remote credits under them as the Mac does.
    public var online: Bool

    public init(lines: [Line], online: Bool) {
        self.lines = lines
        self.online = online
    }

    public var isSynced: Bool { lines.first?.time != nil }

    /// The line being sung `time` seconds into the song: the last one that has started. With several lines at one time (a
    /// translation under each line) it's the last of them. nil before the first line and in plain lyrics.
    public func lineIndex(at time: Double) -> Int? {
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
        guard lines.indices.contains(index) else { return index }
        var i = index
        while i > 0, lines[i - 1].time == lines[index].time { i -= 1 }
        return i
    }

    /// For a line without words in synced lyrics (a pause), how far through it the song is at `position`, 0…1: until the
    /// next line that starts later, or the end of the song. nil for a line with words.
    public func pauseProgress(of index: Int, at position: Double, duration: Double) -> Double? {
        guard lines.indices.contains(index), lines[index].text.isEmpty, let start = lines[index].time else { return nil }
        let end = lines[(index + 1)...].first { ($0.time ?? 0) > start }?.time ?? duration
        guard end > start else { return 0 }
        return min(max((position - start) / (end - start), 0), 1)
    }

    /// For plain lyrics, the line as far down them as the song is through at `position` (they scroll along with it).
    public func plainLine(at position: Double, duration: Double) -> Int {
        let along = duration > 0 ? min(max(position / duration, 0), 1) : 0
        return Int((along * Double(max(lines.count - 1, 0))).rounded())
    }
}
