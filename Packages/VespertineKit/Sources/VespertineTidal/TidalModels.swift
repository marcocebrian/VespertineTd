//
// Vespertine: TIDAL (unofficial, beta). TIDAL's catalogue as its private API (v1) answers it: tracks, albums, artists,
// playlists, pages of them and search results, and how a TIDAL track becomes a streamed song of the library. Read leniently:
// ids arrive as numbers or strings, and anything TIDAL leaves out is optional.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineLibrary
import VespertineStreaming

/// An id as TIDAL sends it, a number or a string, kept as a string.
public struct TidalID: Decodable, Sendable, Hashable, CustomStringConvertible {
    public let value: String

    public init(_ value: String) { self.value = value }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int64.self) {
            value = String(number)
        } else {
            let text = try container.decode(String.self)
            guard !text.isEmpty else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "empty id") }
            value = text
        }
    }

    public var description: String { value }

    /// A track's, album's, artist's or user's id: digits only, so it is one path component of an address.
    public static func isNumeric(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 20 && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A playlist's or picture's id: a UUID's letters, digits and "-".
    public static func isUUID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
    }
}

/// TIDAL's quality tiers, as the API names them.
public enum TidalTier: String, Sendable, CaseIterable, Comparable {
    /// AAC, about 96 kb/s.
    case low = "LOW"
    /// AAC, 320 kb/s.
    case high = "HIGH"
    /// FLAC, 16-bit, 44.1 kHz.
    case lossless = "LOSSLESS"
    /// FLAC up to 24-bit, 192 kHz.
    case hiResLossless = "HI_RES_LOSSLESS"

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (lhs: TidalTier, rhs: TidalTier) -> Bool { lhs.rank < rhs.rank }

    /// The tier a listener's ceiling asks for first.
    public init(_ ceiling: StreamQuality) {
        switch ceiling {
        case .max: self = .hiResLossless
        case .lossless: self = .lossless
        case .high: self = .high
        }
    }

    /// The tier one step down, for asking again when this one is refused.
    public var lower: TidalTier? { self == .low ? nil : Self.allCases[Self.allCases.firstIndex(of: self)! - 1] }

    /// What the listener's ceiling calls this tier.
    public var quality: StreamQuality {
        switch self {
        case .hiResLossless: .max
        case .lossless: .lossless
        case .high, .low: .high
        }
    }

    /// An `audioQuality` value of TIDAL's, including the older names for hi-res.
    init?(api value: String?) {
        switch value?.uppercased() {
        case "LOW": self = .low
        case "HIGH": self = .high
        case "LOSSLESS": self = .lossless
        case "HI_RES", "HI_RES_LOSSLESS": self = .hiResLossless
        default: return nil
        }
    }
}

public struct TidalArtistRef: Decodable, Sendable, Equatable {
    public var id: TidalID?
    public var name: String?
    /// "MAIN" or "FEATURED".
    public var type: String?
}

public struct TidalAlbumRef: Decodable, Sendable, Equatable {
    public var id: TidalID?
    public var title: String?
    /// A picture's UUID.
    public var cover: String?
}

public struct TidalMediaMetadata: Decodable, Sendable, Equatable {
    /// "LOSSLESS", "HIRES_LOSSLESS", "DOLBY_ATMOS" and the like.
    public var tags: [String]?
}

public struct TidalTrack: Decodable, Sendable, Equatable {
    public var id: TidalID
    public var title: String?
    public var version: String?
    public var duration: Double?
    public var trackNumber: Int?
    public var volumeNumber: Int?
    public var isrc: String?
    public var explicit: Bool?
    public var audioQuality: String?
    public var audioModes: [String]?
    public var mediaMetadata: TidalMediaMetadata?
    public var artist: TidalArtistRef?
    public var artists: [TidalArtistRef]?
    public var album: TidalAlbumRef?
    public var streamReady: Bool?
    public var allowStreaming: Bool?
    public var replayGain: Double?
    public var peak: Double?
    public var copyright: String?

    /// The best tier TIDAL lists for the track.
    public var bestTier: TidalTier {
        if mediaMetadata?.tags?.contains("HIRES_LOSSLESS") == true { return .hiResLossless }
        if let tier = TidalTier(api: audioQuality) { return tier }
        return mediaMetadata?.tags?.contains("LOSSLESS") == true ? .lossless : .high
    }

    /// Whether TIDAL has a Dolby Atmos mix of it.
    public var hasAtmos: Bool {
        audioModes?.contains("DOLBY_ATMOS") == true || mediaMetadata?.tags?.contains("DOLBY_ATMOS") == true
    }

    /// Whether TIDAL says it can be streamed at all.
    public var isStreamable: Bool { streamReady != false && allowStreaming != false }

    /// The artists credited, the main ones first, as one name.
    var artistName: String? {
        let names = (artists ?? []).sorted { ($0.type == "MAIN" ? 0 : 1) < ($1.type == "MAIN" ? 0 : 1) }.compactMap(\.name)
        return names.isEmpty ? artist?.name : names.joined(separator: ", ")
    }
}

public struct TidalAlbum: Decodable, Sendable, Equatable {
    public var id: TidalID
    public var title: String?
    public var version: String?
    public var cover: String?
    public var duration: Double?
    public var numberOfTracks: Int?
    public var numberOfVolumes: Int?
    /// "2024-03-01".
    public var releaseDate: String?
    public var type: String?
    public var upc: String?
    public var explicit: Bool?
    public var copyright: String?
    public var audioQuality: String?
    public var audioModes: [String]?
    public var mediaMetadata: TidalMediaMetadata?
    public var artist: TidalArtistRef?
    public var artists: [TidalArtistRef]?
    public var streamReady: Bool?

    public var year: Int? { releaseDate.flatMap { Int($0.prefix(4)) } }
    var artistName: String? {
        let names = (artists ?? []).filter { $0.type != "FEATURED" }.compactMap(\.name)
        return names.isEmpty ? artist?.name : names.joined(separator: ", ")
    }
}

public struct TidalArtist: Decodable, Sendable, Equatable {
    public var id: TidalID
    public var name: String?
    public var picture: String?
}

public struct TidalPlaylist: Decodable, Sendable, Equatable {
    public struct Creator: Decodable, Sendable, Equatable { public var id: TidalID? }

    public var uuid: String
    public var title: String?
    public var description: String?
    public var numberOfTracks: Int?
    public var duration: Double?
    public var lastUpdated: String?
    public var image: String?
    public var squareImage: String?
    /// "USER", "EDITORIAL", "ARTIST".
    public var type: String?
    public var creator: Creator?
}

/// One page of a list TIDAL answers a page at a time.
struct TidalPage<Item: Decodable & Sendable>: Decodable, Sendable {
    var limit: Int?
    var offset: Int?
    var totalNumberOfItems: Int?
    var items: [Item]

    enum CodingKeys: String, CodingKey { case limit, offset, totalNumberOfItems, items }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limit = try? container.decode(Int.self, forKey: .limit)
        offset = try? container.decode(Int.self, forKey: .offset)
        totalNumberOfItems = try? container.decode(Int.self, forKey: .totalNumberOfItems)
        // An item TIDAL sends in a shape this doesn't know is left out, not the whole page.
        items = ((try? container.decode([Failable].self, forKey: .items)) ?? []).compactMap(\.value)
    }

    private struct Failable: Decodable {
        let value: Item?
        init(from decoder: any Decoder) throws { value = try? Item(from: decoder) }
    }
}

/// An entry of a favorites list: what was added, and when.
struct TidalFavorite<Item: Decodable & Sendable>: Decodable, Sendable {
    var created: String?
    var item: Item
}

/// An entry of a playlist: a track, or a video (which Vespertine leaves out).
struct TidalPlaylistItem: Decodable, Sendable {
    var type: String?
    var item: TidalTrack?

    enum CodingKeys: String, CodingKey { case type, item }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decode(String.self, forKey: .type)
        item = type == nil || type == "track" ? try? container.decode(TidalTrack.self, forKey: .item) : nil
    }
}

/// What a search finds, by kind.
public struct TidalSearchResult: Sendable, Equatable {
    public var tracks: [TidalTrack] = []
    public var albums: [TidalAlbum] = []
    public var artists: [TidalArtist] = []
    public var playlists: [TidalPlaylist] = []
}

struct TidalSearchAnswer: Decodable, Sendable {
    var tracks: TidalPage<TidalTrack>?
    var albums: TidalPage<TidalAlbum>?
    var artists: TidalPage<TidalArtist>?
    var playlists: TidalPage<TidalPlaylist>?
}

// MARK: Into the library

public extension TidalTrack {
    /// The streamed song the library keeps for this track. Its format is what TIDAL lists at best, shown with "≈" until it
    /// has played: FLAC 16/44.1 for Lossless, FLAC 24-bit for hi-res (TIDAL lists no rate), AAC for the lossy tiers.
    /// `album`: the album's own answer, when it was asked for, which adds the album artist and the year.
    func song(album full: TidalAlbum? = nil, starred: Bool = false) -> StreamedSong {
        let tier = bestTier
        let lossless = tier >= .lossless
        var name = title ?? id.value
        if let version, !version.isEmpty, !name.contains(version) { name += " (\(version))" }
        let albumID = album?.id?.value ?? full?.id.value
        // Only a Dolby Atmos mix is listed: TIDAL's LOW or HIGH is the mix's, not a stereo tier. Kept as E-AC-3, so nothing
        // marks it with a stereo tier it may not play at.
        let modes = audioModes ?? [], tags = mediaMetadata?.tags ?? []
        let atmosOnly = modes.contains("DOLBY_ATMOS") && !modes.contains("STEREO") && !tags.contains("LOSSLESS") && !tags.contains("HIRES_LOSSLESS")
        var song = StreamedSong(
            id: id.value, title: name, artist: artistName, album: album?.title ?? full?.title, albumArtist: full?.artistName ?? artist?.name,
            albumId: albumID, year: full?.year, trackNumber: trackNumber, discNumber: volumeNumber, duration: duration ?? 0,
            suffix: lossless ? "flac" : "m4a", mediaType: atmosOnly ? "audio/eac3" : (lossless ? "audio/flac" : "audio/mp4"),
            bitrate: lossless ? nil : (tier == .high ? 320 : 96), bitDepth: tier == .hiResLossless ? 24 : (lossless ? 16 : nil),
            sampleRate: tier == .lossless ? 44_100 : nil, channels: 2, size: 0, coverArt: album?.cover ?? full?.cover, isrc: isrc,
            starred: starred)
        if replayGain != nil || peak != nil { song.replayGain = (trackGain: replayGain, trackPeak: peak, albumGain: nil, albumPeak: nil) }
        return song
    }
}

public extension TidalPlaylist {
    func streamed(songIDs: [String]) -> StreamedPlaylist {
        StreamedPlaylist(id: uuid, name: title ?? uuid, songIDs: songIDs)
    }
}
