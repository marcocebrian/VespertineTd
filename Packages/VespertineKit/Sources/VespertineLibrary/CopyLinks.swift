//
// Vespertine: a song you have as a file and on TIDAL is one song (Settings › Library › "Treat local and TIDAL copies as
// one"). Which file and which TIDAL song are the same is kept in `copyLink`, so lists show the song once, the file plays,
// and TIDAL's copy plays when the file can't.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB

/// A file (`trackId`) and a streamed song (`otherTrackId`) that are the same song, and how that was found; or (`notSame`)
/// a pair the listener said is not, which is never linked again.
public struct CopyLink: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public enum How: String, Codable, Sendable {
        /// The same ISRC, with lengths within `CopyLinks.lengthTolerance`.
        case isrc
        /// The same album artist, album (edition labels aside) and title, with lengths within the tolerance.
        case tags
        /// The listener said these are not the same song ("Not the Same Song").
        case notSame
    }

    public var trackId: Int64
    public var otherTrackId: Int64
    public var how: How

    public static let databaseTableName = "copyLink"

    public init(trackId: Int64, otherTrackId: Int64, how: How) {
        self.trackId = trackId
        self.otherTrackId = otherTrackId
        self.how = how
    }
}

/// Finds which files and streamed songs are the same song.
///
/// The rule, narrow on purpose (a wrong link hides a recording; a missed one only lists a song twice):
/// 1. The same ISRC (case, spaces and hyphens aside) with lengths within 2 s, whatever the tags say.
/// 2. Otherwise the same album artist ("&" and "and", case and accents aside) and album (an edition label such as
///    "(Remastered)", "[Deluxe Edition]" or " - Expanded Edition" aside), and the same title (a "(Remastered)" or
///    " - 2025 Remaster" label aside: `LibraryCopies.looseTitle`; "(Live)" stays a recording of its own), with lengths within 2 s.
/// Each file and each streamed song is linked once at most: ISRC links first, then the closest lengths.
public enum CopyLinks {
    /// How far apart two copies' lengths may be, in seconds.
    public static let lengthTolerance: Double = 2

    /// A file and a streamed song.
    public struct Pair: Hashable, Sendable {
        public var file: Int64
        public var streamed: Int64
        public init(file: Int64, streamed: Int64) { self.file = file; self.streamed = streamed }
    }

    /// The links among `files` and `streamed` (tracks without an ID are left out), leaving out the pairs in `refused`.
    public static func match(files: [Track], streamed: [Track], refused: Set<Pair> = []) -> [CopyLink] {
        let files = files.filter { $0.id != nil && !$0.isStreamed }
        let streamed = streamed.filter { $0.id != nil && $0.isStreamed }
        guard !files.isEmpty, !streamed.isEmpty else { return [] }
        var byISRC: [String: [Int]] = [:], byTags: [String: [Int]] = [:]
        for (i, f) in files.enumerated() {
            if let isrc = isrc(f.isrc) { byISRC[isrc, default: []].append(i) }
            byTags[tagKey(f), default: []].append(i)
        }
        // Every possible link: ISRC ones before tag ones, then the closest lengths, then the order given.
        var candidates: [(how: CopyLink.How, delta: Double, file: Int, streamed: Int)] = []
        for (si, s) in streamed.enumerated() {
            var seen = Set<Int>()
            if let isrc = isrc(s.isrc) {
                for fi in byISRC[isrc] ?? [] where seen.insert(fi).inserted {
                    let delta = abs(files[fi].duration - s.duration)
                    if delta <= lengthTolerance { candidates.append((.isrc, delta, fi, si)) }
                }
            }
            for fi in byTags[tagKey(s)] ?? [] where !seen.contains(fi) {
                let delta = abs(files[fi].duration - s.duration)
                if delta <= lengthTolerance { candidates.append((.tags, delta, fi, si)) }
            }
        }
        candidates.sort { a, b in
            let (ra, rb) = (a.how == .isrc ? 0 : 1, b.how == .isrc ? 0 : 1)
            return (ra, a.delta, a.file, a.streamed) < (rb, b.delta, b.file, b.streamed)
        }
        var usedFiles = Set<Int>(), usedStreamed = Set<Int>()
        var links: [CopyLink] = []
        for c in candidates where !usedFiles.contains(c.file) && !usedStreamed.contains(c.streamed) {
            guard let file = files[c.file].id, let other = streamed[c.streamed].id,
                  !refused.contains(Pair(file: file, streamed: other)) else { continue }
            usedFiles.insert(c.file)
            usedStreamed.insert(c.streamed)
            links.append(CopyLink(trackId: file, otherTrackId: other, how: c.how))
        }
        return links
    }

    /// An ISRC as compared: upper case, letters and digits only. Nil when there is none.
    static func isrc(_ code: String?) -> String? {
        guard let code else { return nil }
        let kept = String(code.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return kept.count >= 10 ? kept : nil
    }

    /// What two copies of a song share when they are the same song by their tags.
    static func tagKey(_ t: Track) -> String {
        "\(artistName(t.displayAlbumArtist))\u{1F}\(albumName(t.displayAlbum))\u{1F}\(LibraryCopies.looseTitle(t.title))"
    }

    /// An artist's name as compared: "&" as "and", without case, accents, spaces or punctuation.
    public static func artistName(_ name: String) -> String {
        comparable(name.replacingOccurrences(of: "&", with: " and "))
    }

    /// Words that make a bracketed or dashed part of an album's title an edition label, not part of its name.
    private static let editionWords = #"remaster|deluxe|expanded|edition|anniversary|bonus|reissue|special|collector|legacy|version"#

    /// An album's title as compared: without edition labels ("(Remastered)", "[Deluxe Edition]", " - Expanded Edition",
    /// "(2025 Remaster)"), "&" as "and", and without case, accents, spaces or punctuation.
    public static func albumName(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let bracketed = #"\s*(\([^()]*(?:"# + editionWords + #")[^()]*\)|\[[^\[\]]*(?:"# + editionWords + #")[^\[\]]*\])\s*$"#
        let dashed = #"\s+[-–—]\s+[^-–—]*(?:"# + editionWords + #")[^-–—]*$"#
        while let range = t.range(of: bracketed, options: [.regularExpression, .caseInsensitive])
                ?? t.range(of: dashed, options: [.regularExpression, .caseInsensitive]), !range.isEmpty, range.lowerBound > t.startIndex {
            t.removeSubrange(range)
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return comparable(t.replacingOccurrences(of: "&", with: " and "))
    }

    private static func comparable(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

public extension LibraryDatabase {
    /// Every link and refusal (`CopyLink.How.notSame`).
    func copyLinks() throws -> [CopyLink] {
        try writer.read { db in try CopyLink.order(Column("trackId"), Column("otherTrackId")).fetchAll(db) }
    }

    /// Finds the files and streamed songs that are the same song (`CopyLinks.match`) and keeps them in `copyLink` in place
    /// of the links found before; the listener's refusals stay, and are kept out. `streamedSourceIDs`: the sources whose
    /// songs may be linked (TIDAL's account); nil, every music server's. Files gone missing are linked too, so the streamed
    /// copy plays in their place. Returns the number of links.
    @discardableResult
    func linkCopies(streamedSourceIDs: Set<Int64>?) throws -> Int {
        try writer.write { db in
            let prefix = StreamLocation.prefix
            var streamed = try Track.fetchAll(db, sql: "SELECT * FROM track WHERE filePath = '' AND location LIKE '\(prefix)%' AND isMissing = 0")
            if let streamedSourceIDs { streamed = streamed.filter { $0.sourceId.map(streamedSourceIDs.contains) ?? false } }
            let refused = Set(try CopyLink.filter(Column("how") == CopyLink.How.notSame.rawValue).fetchAll(db)
                .map { CopyLinks.Pair(file: $0.trackId, streamed: $0.otherTrackId) })
            let links: [CopyLink]
            if streamed.isEmpty {
                links = []
            } else {
                let files = try Track.fetchAll(db, sql: "SELECT * FROM track WHERE NOT (filePath = '' AND location LIKE '\(prefix)%')")
                links = CopyLinks.match(files: files, streamed: streamed, refused: refused)
            }
            let before = Set(try CopyLink.filter(Column("how") != CopyLink.How.notSame.rawValue).fetchAll(db))
            guard before != Set(links) else { return links.count }
            try db.execute(sql: "DELETE FROM copyLink WHERE how != ?", arguments: [CopyLink.How.notSame.rawValue])
            for link in links { try link.insert(db) }
            return links.count
        }
    }

    /// The listener says a file and a streamed song are not the same song (`notSame`): their link goes and is never made
    /// again. False takes that back; the next `linkCopies` links them again if they still match.
    func setNotSameSong(_ notSame: Bool, file: Int64, streamed: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM copyLink WHERE trackId = ? AND otherTrackId = ?", arguments: [file, streamed])
            if notSame {
                try CopyLink(trackId: file, otherTrackId: streamed, how: .notSame).insert(db)
            }
        }
    }
}

public extension LibraryDatabase {
    /// The files and streamed songs linked as one song now (refusals left out), each as its track.
    func linkedCopies() throws -> [(file: Track, streamed: Track)] {
        try writer.read { db in
            let links = try CopyLink.filter(Column("how") != CopyLink.How.notSame.rawValue).fetchAll(db)
            guard !links.isEmpty else { return [] }
            let ids = Set(links.flatMap { [$0.trackId, $0.otherTrackId] })
            let tracks = Dictionary(try Track.filter(ids.contains(Column("id"))).fetchAll(db).compactMap { t in t.id.map { ($0, t) } },
                                    uniquingKeysWith: { a, _ in a })
            return links.compactMap { link in
                guard let file = tracks[link.trackId], let streamed = tracks[link.otherTrackId] else { return nil }
                return (file, streamed)
            }
        }
    }
}
