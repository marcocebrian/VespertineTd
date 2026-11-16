//
// Vespertine: favorite songs: the heart button, its table cell, and the Favorites page.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import VespertineLibrary
import VespertineVisualizer
import SwiftUI
import VespertineTidal

/// A quiet heart: an outline in the faintest ink until the song is a favorite, then filled brass.
struct FavoriteButton: View {
    /// Optional on purpose: table rows being torn down lose their environment for a last layout pass,
    /// and a required lookup traps there. Tables pass the model in instead.
    @Environment(AppModel.self) private var environmentModel: AppModel?
    let track: Track?
    var size: CGFloat = 13
    var appModel: AppModel? = nil
    @State private var hovering = false
    @State private var bounce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A song a control app sent is not the library's to favorite.
        if let model = appModel ?? environmentModel, track?.isTransient != true { button(model) }
    }

    private func button(_ model: AppModel) -> some View {
        let isOn = model.library.isFavorite(track)
        return Button {
            guard let track else { return }
            if !isOn, !reduceMotion { bounce += 1 }
            model.toggleFavorite([track])
        } label: {
            Image(systemName: isOn ? "heart.fill" : "heart")
                .font(.system(size: size, weight: .regular))
                .rowForeground(isOn ? Palette.brass : hovering ? Palette.text2 : Palette.text3)
                .contentTransition(.symbolEffect(.replace.downUp))
                .symbolEffect(.bounce.up, options: .nonRepeating, value: bounce)
                .frame(width: size + 9, height: size + 9)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(track?.id == nil)
        .help(isOn ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"))
        .accessibilityLabel(isOn ? Text("Remove from Favorites") : Text("Add to Favorites"))
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// The heart column of track tables: a filled heart on favorites; on other songs the outline appears only
/// where it's wanted (the pointer is over it, the row is selected, or the song is playing).
struct FavoriteCell: View {
    let model: AppModel
    let track: Track
    var emphasized = false
    @State private var hovering = false
    /// Increased in a selected row of the table that has focus, which is when the selection is drawn in the accent color.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let visible = hovering || emphasized || prominence == .increased || model.library.isFavorite(track)
        // A TIDAL song whose heart hasn't reached TIDAL yet shows the "waiting to sync" clock instead, until it has.
        let waiting = model.library.includesTidal && track.isTidalTrack
            && URL(string: track.location).flatMap(TidalPlayback.trackId(from:)).map(model.tidal.pendingFavorites.contains) == true
        FavoriteButton(track: track, size: 11, appModel: model)
            .opacity(waiting ? 0 : visible ? 1 : 0)
            .overlay {
                if waiting {
                    Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.text3)
                        .help("Waiting to sync with TIDAL").allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Every favorite song, the most recently favorited first: once each, in the version that suits the output, with
/// its other versions named beside it as on album pages. A list unless the listener chooses one of the 3D ways the
/// albums pages have (AlbumStageViews): then each song stands there in its album's cover, or each album once.
struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @State private var list = SongList()
    @AppStorage(FavoritesStage.displayKey) private var displayName = AlbumDisplay.grid.rawValue
    @AppStorage(FavoritesStage.byAlbumKey) private var byAlbum = false

    var body: some View {
        let style = AlbumStageShared.renderer == nil ? nil : AlbumDisplay(rawValue: displayName)?.stage
        SongsPage(scope: .sidebar(.favorites), title: String(localized: "Favorites"), list: list, countsSongs: true,
                  stage: style.map { FavoritesStage(style: $0, byAlbum: byAlbum) }) {
            if !list.tracks.isEmpty {
                if style != nil {
                    Picker("Show", selection: $byAlbum) {
                        Text("Songs").tag(false)
                        Text("Albums").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if AlbumStageShared.renderer != nil {
                    AlbumDisplayPicker(key: FavoritesStage.displayKey,
                                       plain: (String(localized: "List", comment: "Favorites page, a way of showing the favorite songs: the ordinary list (a table of songs), as opposed to the 3D ways (Carousel, CD Cases…)."), "list.bullet"))
                }
            }
        } empty: {
            VStack(spacing: 10) {
                Image(systemName: "heart")
                    .font(.system(size: 30, weight: .ultraLight))
                    .foregroundStyle(Palette.brass)
                Text("No favorites yet").font(Typeface.serif(18)).foregroundStyle(Palette.text2)
                Text("Click \(Image(systemName: "heart")) beside a song while it plays, or choose Add to Favorites from any song’s menu.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.text3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: "\(model.library.favoriteIDs.hashValue)#\(model.library.revision)") {
            list = SongList(songs: model.library.favoriteTracks(), model: model)
        }
    }
}

// MARK: - Favorites in 3D

/// A page of songs in 3D: which of the ways, and whether its songs stand there or the albums they are on.
struct FavoritesStage: Equatable {
    var style: AlbumStageStyle
    var byAlbum: Bool

    /// Favorites' own choices: the albums pages changing theirs leaves the list of favorites a list.
    static let displayKey = "favoritesDisplay"
    static let byAlbumKey = "favoritesStageByAlbum"

    /// A song as it stands on the stage: in its album's cover, under its own name.
    static func entry(_ track: Track, album: Album?) -> AlbumStageEntry {
        let artist = track.displayArtist.libraryDisplayName
        return AlbumStageEntry(id: "song-\(track.id ?? -1)-\(track.location)", title: track.title.libraryDisplayName, artist: artist,
                               byline: "\(artist) · \(track.displayAlbum.libraryDisplayName)",
                               artworkKey: track.artworkKey ?? album?.artworkKey, format: track.formatSummary, isHiRes: track.isHiRes)
    }

    /// The songs' albums, each once, where its first song is in the list, with its songs in the list's order.
    static func albums(of songs: [Track], library: [String: Album]) -> [(entry: AlbumStageEntry, songs: [Track])] {
        var order: [String] = []
        var groups: [String: [Track]] = [:]
        for song in songs {
            let key = song.albumKey
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(song)
        }
        return order.map { key in
            let songs = groups[key] ?? []
            let first = songs[0]
            let entry: AlbumStageEntry
            if let album = library[key] {
                entry = AlbumStageEntry(id: key, title: album.title.libraryDisplayName, artist: album.artist.libraryDisplayName,
                                        artworkKey: album.artworkKey ?? first.artworkKey,
                                        format: album.year.map { "\(album.formatSummary) · \(String($0))" } ?? album.formatSummary,
                                        isHiRes: album.isHiRes)
            } else {
                entry = AlbumStageEntry(id: key, title: first.displayAlbum.libraryDisplayName,
                                        artist: first.displayAlbumArtist.libraryDisplayName, artworkKey: first.artworkKey,
                                        format: first.formatSummary, isHiRes: first.isHiRes)
            }
            return (entry, songs)
        }
    }
}

/// A page's songs on the stage. Play starts the page at the chosen song (or plays the chosen album's songs that are on
/// the page); Go to Album opens the album.
struct SongStagePage: View {
    @Environment(AppModel.self) private var model
    let stage: FavoritesStage
    let songs: [Track]
    let pageKey: String
    /// The songs the page's filter lets play.
    var allowing: ((Track) -> Bool)? = nil

    var body: some View {
        let current = model.player.state != .stopped ? model.player.currentLibraryTrack : nil
        if stage.byAlbum {
            let albums = FavoritesStage.albums(of: songs, library: model.library.albumsByKey)
            StagePage(style: stage.style, entries: albums.map(\.entry), pageKey: pageKey + ".albums", sortedByTitle: true,
                      name: String(localized: "Favorites"), playing: current?.albumKey,
                      open: { index in if albums.indices.contains(index) { model.openAlbum(albums[index].entry.id) } },
                      play: { index in
                          if albums.indices.contains(index) { model.player.play(albums[index].songs, shuffled: false, allowing: allowing) }
                      },
                      menu: { index in if albums.indices.contains(index) { TrackMenu(tracks: albums[index].songs) } })
        } else {
            let albums = model.library.albumsByKey
            let entries = songs.map { FavoritesStage.entry($0, album: albums[$0.albumKey]) }
            StagePage(style: stage.style, entries: entries, pageKey: pageKey + ".songs", sortedByTitle: true,
                      name: String(localized: "Favorites"),
                      playing: current.flatMap { now in songs.firstIndex { $0.id == now.id } }.map { entries[$0].id },
                      open: { index in if songs.indices.contains(index) { model.openAlbum(songs[index].albumKey) } },
                      play: { index in if songs.indices.contains(index) { model.player.play(songs, startAt: index, allowing: allowing) } },
                      menu: { index in if songs.indices.contains(index) { TrackMenu(tracks: [songs[index]]) } })
        }
    }
}
