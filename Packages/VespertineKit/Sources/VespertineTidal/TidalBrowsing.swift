//
// Vespertine (this fork): more of TIDAL to browse, read when a page opens and written nowhere: the account's mixes (My Mix 1,
// Daily Discovery…) with their covers, a mix's songs, and new releases of the artists the account has hearted.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineLibrary
import VespertineStreaming

/// A picture TIDAL gives as a full address (a mix's cover), with its width when TIDAL says it.
public struct TidalImage: Decodable, Sendable, Hashable {
    public var url: URL
    public var width: Int?

    public init(url: URL, width: Int? = nil) { self.url = url; self.width = width }
}

/// A TIDAL mix: an id, its titles and its cover in the sizes TIDAL sends (as TidalSwiftLib 0.4 reads it).
public struct TidalMix: Decodable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var subTitle: String?
    /// The cover, smallest first; empty for a mix without one.
    public var images: [TidalImage]

    public init(id: String, title: String, subTitle: String? = nil, images: [TidalImage] = []) {
        self.id = id; self.title = title; self.subTitle = subTitle; self.images = images
    }

    /// The smallest cover at least `minimumWidth` pixels wide, or the largest there is.
    public func imageURL(minimumWidth: Int) -> URL? {
        (images.first { ($0.width ?? 0) >= minimumWidth } ?? images.last)?.url
    }

    private enum Keys: String, CodingKey { case id, title, subTitle, images, mixImages, SMALL, MEDIUM, LARGE }
    private struct Skipped: Decodable { init(from decoder: any Decoder) throws {} }

    // `images` is `{SMALL, MEDIUM, LARGE: {width, height, url}}` in v1 lists, `mixImages` an array of `{url, width?}` in pages.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subTitle = try? c.decodeIfPresent(String.self, forKey: .subTitle)
        var found: [TidalImage] = []
        if let sizes = try? c.nestedContainer(keyedBy: Keys.self, forKey: .images) {
            found = [Keys.SMALL, .MEDIUM, .LARGE].compactMap { try? sizes.decode(TidalImage.self, forKey: $0) }
        } else if var list = try? c.nestedUnkeyedContainer(forKey: .mixImages) {
            while !list.isAtEnd {
                if let image = try? list.decode(TidalImage.self) { found.append(image) } else { _ = try? list.decode(Skipped.self) }
            }
        }
        images = found.filter { $0.url.scheme == "https" || $0.url.scheme == "http" }
        if images.allSatisfy({ $0.width != nil }) { images.sort { $0.width! < $1.width! } }
    }

    /// A mix's id: letters and digits only, so it can be part of a path.
    static func isValidID(_ id: String) -> Bool { !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
}

/// A credit role (Producer, Composer…) and who held it.
public struct TidalCredit: Decodable, Sendable, Hashable {
    public struct Contributor: Decodable, Sendable, Hashable {
        public var name: String
    }
    public var type: String
    public var contributors: [Contributor]
}

/// What TIDAL says of one song, for the inspector: its facts, its credits and its lyrics.
public struct TidalSongDetails: Sendable, Equatable {
    public var trackID: String
    public var albumID: String?
    /// TIDAL's quality name (HI_RES_LOSSLESS…) and its media tags.
    public var audioQuality: String?
    public var mediaTags: [String] = []
    public var isrc: String?
    public var upc: String?
    public var copyright: String?
    public var releaseDate: String?
    public var explicit = false
    public var replayGain: Double?
    public var credits: [TidalCredit] = []
    public var lyrics: String?
}

public extension TidalProvider {
    /// The account's mixes. Throws when TIDAL doesn't offer them to this client.
    func mixes() async throws -> [TidalMix] {
        try running()
        let user = try await client.userID(.browsing)
        return try await client.all(TidalMix.self, "users/\(user)/mixes", [], .browsing, id: \.id).filter { TidalMix.isValidID($0.id) }
    }

    /// A mix's songs in order (videos left out), to play without adding them to the library.
    func mixSongs(_ id: String) async throws -> [StreamedSong] {
        try running()
        guard TidalMix.isValidID(id) else { throw StreamingError.malformedAnswer }
        let tracks = try await client.all(TidalPlaylistItem.self, "mixes/\(id)/items", [], .browsing, id: { $0.item?.id.value ?? "video" }, unique: false)
            .compactMap(\.item)
        return noted(tracks).filter(\.isStreamable).map { $0.song() }
    }

    /// Track Radio: songs like `songID`, as TIDAL picks them (up to `limit`), without the song itself, each once.
    func trackRadio(_ songID: String, limit: Int = 100) async throws -> [StreamedSong] {
        try running()
        guard TidalID.isNumeric(songID) else { throw StreamingError.malformedAnswer }
        let page = try await client.decode(TidalPage<TidalTrack>.self, "tracks/\(songID)/radio", [("limit", String(limit)), ("offset", "0")], .browsing)
        var seen: Set<String> = [songID]
        return noted(page.items).filter { $0.isStreamable && seen.insert($0.id.value).inserted }.map { $0.song() }
    }

    /// One song as TIDAL lists it, for the library (the seed of a radio started from a song that isn't in it).
    func song(_ songID: String) async throws -> StreamedSong {
        try running()
        guard TidalID.isNumeric(songID) else { throw StreamingError.malformedAnswer }
        return noted([try await client.track(songID, .browsing)])[0].song()
    }

    /// The song's facts, credits and lyrics. Credits, lyrics and the album's UPC are asked for together; one TIDAL doesn't
    /// have is left empty.
    func details(_ songID: String) async throws -> TidalSongDetails {
        try running()
        guard TidalID.isNumeric(songID) else { throw StreamingError.malformedAnswer }
        let client = client
        let track = try await client.track(songID, .browsing)
        struct Lyrics: Decodable { var lyrics: String? }
        async let credits = try? client.decode([TidalCredit].self, "tracks/\(songID)/credits", [], .browsing)
        async let lyrics = try? client.decode(Lyrics.self, "tracks/\(songID)/lyrics", [], .browsing)
        let albumID = track.album?.id?.value
        async let album: TidalAlbum? = if let albumID { try? await client.album(albumID, .browsing) } else { nil }
        let full = await album
        return TidalSongDetails(
            trackID: songID, albumID: albumID, audioQuality: track.audioQuality, mediaTags: track.mediaMetadata?.tags ?? [],
            isrc: track.isrc, upc: full?.upc, copyright: track.copyright ?? full?.copyright, releaseDate: full?.releaseDate,
            explicit: track.explicit == true, replayGain: track.replayGain,
            credits: (await credits ?? []).filter { !$0.contributors.isEmpty },
            lyrics: (await lyrics)?.lyrics.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
    }

    /// A mix's cover. Only TIDAL's own https addresses are fetched, without a token (and 127.0.0.1 when a test or the demo
    /// allows loopback).
    func mixCover(_ url: URL) async throws -> Data {
        try running()
        guard let host = url.host() else { throw StreamingError.insecureAddress }
        let tidal = url.scheme == "https" && (host == "tidal.com" || host.hasSuffix(".tidal.com"))
        let loopback = allowsLoopbackHTTP && url.scheme == "http" && (host == "127.0.0.1" || host == "localhost")
        guard tidal || loopback else { throw StreamingError.insecureAddress }
        let (data, response) = try await client.http.send(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData), .browsing)
        guard response.statusCode == 200, !data.isEmpty else { throw StreamingError.status(response.statusCode) }
        return data
    }

    /// New releases of the artists the account has hearted (the first `artists` of them): their albums of the last 180 days,
    /// newest first. An artist whose albums can't be read is left out; a request to wait or a sign-in TIDAL turns down ends it.
    func newReleases(artists: Int = 20, now: Date = .now) async throws -> [TidalCatalogueAlbum] {
        try running()
        let favorites = try await client.favoriteArtists(.browsing).prefix(artists)
        var albums: [TidalAlbum] = []
        for artist in favorites {
            try Task.checkCancellation()
            do {
                albums += try await client.artistAlbums(artist.id.value, .browsing)
            } catch let error as StreamingError {
                switch error {
                case .askedToWait, .signedOut, .off: throw error
                default: continue
                }
            } catch {
                continue
            }
        }
        return Self.newReleases(albums, now: now, limit: 50).map(\.catalogue)
    }

    /// Albums released in the 180 days up to `now`, newest first, each once.
    static func newReleases(_ albums: [TidalAlbum], now: Date, limit: Int) -> [TidalAlbum] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        let start = now.addingTimeInterval(-180 * 86_400)
        var seen = Set<String>()
        let dated = albums.compactMap { album -> (TidalAlbum, Date)? in
            guard album.streamReady != false, let text = album.releaseDate, let date = formatter.date(from: String(text.prefix(10))),
                  date >= start, date <= now, seen.insert(album.id.value).inserted else { return nil }
            return (album, date)
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}
