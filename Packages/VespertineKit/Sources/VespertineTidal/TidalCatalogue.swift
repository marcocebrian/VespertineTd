//
// Vespertine: TIDAL's catalogue for the app's browse pages: search across artists, albums and songs, an album's page and an
// artist's page. Pages are read on demand at browsing priority and write nothing to the library; a song played from one is
// a transient track, and an album joins the library only when the listener adds it to their collection (a heart on TIDAL).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineLibrary
import VespertineStreaming

/// An album as a browse page shows it.
public struct TidalCatalogueAlbum: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String?
    public var artistID: String?
    public var year: Int?
    public var songCount: Int?
    /// TIDAL's cover id (a UUID), for `TidalProvider.cover(_:size:)`.
    public var cover: String?
    /// The best TIDAL lists for it: Max (hi-res), Lossless or High.
    public var quality: StreamQuality
    public var hasAtmos: Bool
    /// Only a Dolby Atmos mix is listed (no stereo version): TIDAL's tier then describes the lossy mix, not what may play.
    public var atmosOnly: Bool
    public var explicit: Bool

    public init(id: String, title: String, artist: String? = nil, artistID: String? = nil, year: Int? = nil, songCount: Int? = nil,
                cover: String? = nil, quality: StreamQuality = .lossless, hasAtmos: Bool = false, atmosOnly: Bool = false, explicit: Bool = false) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistID = artistID
        self.year = year
        self.songCount = songCount
        self.cover = cover
        self.quality = quality
        self.hasAtmos = hasAtmos
        self.atmosOnly = atmosOnly
        self.explicit = explicit
    }
}

/// An artist as a browse page shows them.
public struct TidalCatalogueArtist: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// TIDAL's picture id (a UUID).
    public var picture: String?

    public init(id: String, name: String, picture: String? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
    }
}

/// What a search of the whole catalogue finds.
public struct TidalSearchPage: Sendable, Equatable {
    public var artists: [TidalCatalogueArtist] = []
    public var albums: [TidalCatalogueAlbum] = []
    public var songs: [StreamedSong] = []

    public init(artists: [TidalCatalogueArtist] = [], albums: [TidalCatalogueAlbum] = [], songs: [StreamedSong] = []) {
        self.artists = artists
        self.albums = albums
        self.songs = songs
    }

    public var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty }
}

/// An album's page: the album, its songs in order, and whether it is in the listener's collection.
public struct TidalAlbumPage: Sendable, Equatable {
    public var album: TidalCatalogueAlbum
    public var songs: [StreamedSong]
    public var inCollection: Bool
}

/// An artist's page: their most played songs and their albums, EPs and singles.
public struct TidalArtistPage: Sendable, Equatable {
    public var artist: TidalCatalogueArtist
    public var topSongs: [StreamedSong]
    public var albums: [TidalCatalogueAlbum]
    public var singles: [TidalCatalogueAlbum]
}

extension TidalAlbum {
    var catalogue: TidalCatalogueAlbum {
        var name = title ?? id.value
        if let version, !version.isEmpty, !name.contains(version) { name += " (\(version))" }
        let tags = mediaMetadata?.tags ?? []
        let quality: StreamQuality = tags.contains("HIRES_LOSSLESS") ? .max
            : (TidalTier(api: audioQuality)?.quality ?? (tags.contains("LOSSLESS") ? .lossless : .high))
        return TidalCatalogueAlbum(id: id.value, title: name, artist: artistName, artistID: (artists?.first { $0.type != "FEATURED" }?.id ?? artist?.id)?.value,
                                   year: year, songCount: numberOfTracks, cover: cover, quality: quality,
                                   hasAtmos: audioModes?.contains("DOLBY_ATMOS") == true || tags.contains("DOLBY_ATMOS"),
                                   atmosOnly: (audioModes ?? []).contains("DOLBY_ATMOS") && !(audioModes ?? []).contains("STEREO")
                                       && !tags.contains("LOSSLESS") && !tags.contains("HIRES_LOSSLESS"),
                                   explicit: explicit == true)
    }
}

extension TidalArtist {
    var catalogue: TidalCatalogueArtist { TidalCatalogueArtist(id: id.value, name: name ?? id.value, picture: picture) }
}

public extension TidalProvider {
    /// Searches the whole catalogue: artists, albums and songs that can be streamed.
    func searchCatalogue(_ text: String, limit: Int = 24) async throws -> TidalSearchPage {
        try running()
        let found = try await client.search(text, limit: limit)
        return TidalSearchPage(artists: found.artists.map(\.catalogue),
                               albums: found.albums.filter { $0.streamReady != false }.map(\.catalogue),
                               songs: noted(found.tracks).filter(\.isStreamable).map { $0.song() })
    }

    /// An album's page. Whether it is in the collection is read from the account's hearted albums.
    func albumPage(_ id: String) async throws -> TidalAlbumPage {
        try running()
        async let album = client.album(id)
        async let tracks = client.albumTracks(id)
        async let hearted = client.favoriteAlbums(.browsing)
        let full = try await album
        let songs = try await noted(tracks).filter(\.isStreamable).map { $0.song(album: full) }
        let inCollection = (try? await hearted)?.contains { $0.id == full.id } ?? false
        return TidalAlbumPage(album: full.catalogue, songs: songs, inCollection: inCollection)
    }

    /// An artist's page: up to ten top songs, then their albums, then EPs and singles, newest first.
    func artistPage(_ id: String) async throws -> TidalArtistPage {
        try running()
        async let artist = client.artist(id)
        async let top = client.artistTopTracks(id, limit: 10)
        async let albums = client.artistAlbums(id)
        async let singles = client.artistAlbums(id, filter: "EPSANDSINGLES")
        func newest(_ list: [TidalAlbum]) -> [TidalCatalogueAlbum] { list.map(\.catalogue).sorted { ($0.year ?? 0) > ($1.year ?? 0) } }
        return TidalArtistPage(artist: try await artist.catalogue, topSongs: try await noted(top).filter(\.isStreamable).map { $0.song() },
                               albums: newest(try await albums), singles: newest((try? await singles) ?? []))
    }

    /// A cover or an artist's picture, small enough for a page (no token is sent for these).
    func cover(_ uuid: String, size: Int = 320) async throws -> Data {
        try running()
        return try await client.image(uuid, size: size, .browsing)
    }
}
