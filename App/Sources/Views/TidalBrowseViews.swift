//
// Vespertine: TIDAL (unofficial, beta) in the main window. The sidebar's TIDAL section (My Collection and the account's
// playlists), a TIDAL scope for search, and album and artist pages of the whole catalogue. Catalogue pages are read when
// opened and write nothing to the library: their songs play as transient tracks, and an album joins My Collection only when
// the listener adds it (a heart on TIDAL, then a sync). Off, none of this is shown and nothing is sent.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import ImageIO
import SwiftUI
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

// MARK: - Model

extension StreamingModel {
    /// TIDAL's account and its provider, while TIDAL is on and has one.
    func tidalAccount() -> (source: LibrarySource, provider: TidalProvider)? {
        guard let source = accounts(Tidal.providerID).first, let account = source.streamedAccount,
              let provider = core.provider(Tidal.providerID, account: account.account) as? TidalProvider else { return nil }
        return (source, provider)
    }

    /// Whether the sidebar has a TIDAL section and search a TIDAL scope.
    var tidalShown: Bool { isOn(Tidal.providerID) && !accounts(Tidal.providerID).isEmpty }
}

extension AppModel {
    /// Plays catalogue songs from TIDAL without adding them to the library.
    /// Their covers are fetched as they start and kept in memory (`CatalogueCovers`), as nothing in the library has them.
    func playTidal(_ songs: [StreamedSong], startAt index: Int = 0, shuffled: Bool = false) {
        guard let (source, provider) = streaming.tidalAccount(), let account = source.streamedAccount?.account, !songs.isEmpty else { return }
        let tracks = songs.map { $0.transientTrack(provider: Tidal.providerID, account: account, sourceID: source.id) }
        player.play(tracks, startAt: index, shuffled: shuffled)
        let covers = catalogueCovers
        Task { await covers.remember(songs, as: tracks, startAt: index) { try? await provider.cover($0, size: 640) } }
    }

    func openTidalAlbum(_ id: String) { path.append(.tidalAlbum(id)) }
    func openTidalArtist(_ id: String) { path.append(.tidalArtist(id)) }
}

enum TidalWords {
    static var collection: String { String(localized: "My Collection", comment: "Sidebar, TIDAL section: the songs, albums and playlists the listener has hearted on TIDAL.") }
    static var notInLibrary: String {
        String(localized: "From TIDAL. Plays without being added to your library.", comment: "A TIDAL album or artist page: the songs stream from TIDAL and are not kept.")
    }
    static var add: String { String(localized: "Add to My Collection", comment: "A TIDAL album page: hearts the album on TIDAL, which brings it into the library.") }
    static var added: String { String(localized: "In My Collection", comment: "A TIDAL album page: the album is hearted on TIDAL and in the library.") }
    static var searchScope: String { String(localized: "Search in", comment: "Search results: choose between searching the library and searching TIDAL.") }
    static var library: String { String(localized: "Library", comment: "Search scope: the listener's own library.") }
    static var topSongs: String { String(localized: "Top Songs", comment: "A TIDAL artist page: the artist's most played songs.") }
    static var singles: String { String(localized: "EPs and Singles", comment: "A TIDAL artist page: the artist's EPs and singles.") }
    static var nothing: String { String(localized: "TIDAL has nothing for this search.", comment: "Searching TIDAL found nothing.") }
    static var signIn: String { String(localized: "Sign in to TIDAL in Settings › Library to browse it.", comment: "A TIDAL page when the account is not signed in.") }

    /// "MAX", "LOSSLESS", "HIGH" beside a song or an album.
    static func badge(_ quality: StreamQuality) -> String { StreamDelivery.name(quality).uppercased() }
}

/// What a TIDAL album or song is marked with: never more than this listener will get.
enum TidalBadges {
    /// The tier TIDAL lists, kept within the listener's quality and what the sign-in allows; none for an album that is only a
    /// Dolby Atmos mix (TIDAL's tier there describes the lossy mix, not the stereo version that may play).
    static func tier(_ listed: StreamQuality, ceiling: StreamQuality?, limit: StreamQuality?, atmosOnly: Bool = false) -> StreamQuality? {
        guard !atmosOnly else { return nil }
        return [listed, ceiling ?? .max, limit ?? .max].min()
    }

    /// A song's mark: ATMOS for a song that is only a Dolby Atmos mix (nothing while the switch is off: its stereo tier isn't
    /// known until it plays), else its tier as above.
    static func song(_ song: StreamedSong, ceiling: StreamQuality?, limit: StreamQuality?, immersive: Bool) -> String? {
        if song.mediaType == "audio/eac3" { return immersive ? "ATMOS" : nil }
        let listed: StreamQuality = song.bitDepth == 24 ? .max : (song.suffix == "flac" ? .lossless : .high)
        return tier(listed, ceiling: ceiling, limit: limit).map(TidalWords.badge)
    }

    /// Whether a song's Dolby Atmos mix plays here: the listener's switch is on and the output is one macOS can render to (not
    /// a speaker group, where the stereo version plays).
    static func playsAtmos(immersive: Bool, onSpeakerGroup: Bool) -> Bool { immersive && !onSpeakerGroup }

    static var atmosInStereo: String {
        String(localized: "Dolby Atmos album, plays in stereo here", comment: "A TIDAL album page: the album is a Dolby Atmos mix, and its stereo version plays here, because the listener’s Dolby Atmos switch is off or the output is a speaker group.")
    }

    /// An album's marks after its year and song count: its tier (as above), then DOLBY ATMOS, or that it plays in stereo here.
    static func albumLine(_ album: TidalCatalogueAlbum, ceiling: StreamQuality?, limit: StreamQuality?, immersive: Bool) -> [String] {
        var parts: [String] = []
        if let tier = tier(album.quality, ceiling: ceiling, limit: limit, atmosOnly: album.atmosOnly) { parts.append(TidalWords.badge(tier)) }
        if album.hasAtmos { parts.append(immersive ? "DOLBY ATMOS" : atmosInStereo) }
        return parts
    }
}

extension StreamingModel {
    /// The most TIDAL sends this listener: their quality, and what the signed-in account allows.
    var tidalCeiling: (ceiling: StreamQuality?, limit: StreamQuality?) {
        _ = qualityVersion
        let limit = accounts(Tidal.providerID).first.flatMap { state($0).limit }
        return (quality(Tidal.providerID), limit)
    }
}

// MARK: - Sidebar

/// The sidebar's TIDAL section: My Collection (the account's page) and the account's playlists.
struct TidalSidebarSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.streaming.tidalShown, let source = model.streaming.accounts(Tidal.providerID).first, let id = source.id {
            Section(Tidal.name) {
                Label {
                    HStack {
                        Text(verbatim: TidalWords.collection).lineLimit(1)
                        Spacer(minLength: 4)
                        if model.streaming.state(source).syncing { ProgressView().controlSize(.mini) }
                    }
                } icon: {
                    Image(systemName: "heart")
                }
                .tag(SidebarItem.source(id))
                .contextMenu { Button("Refresh") { model.streaming.sync(source) } }
                TidalDownloadsSidebarRow()
                ForEach(model.library.playlists.filter { model.streaming.tidalPlaylists.contains($0.id ?? -1) }) { playlist in
                    if let id = playlist.id {
                        Label {
                            Text(playlist.name.libraryDisplayName).lineLimit(1)
                        } icon: {
                            Image(systemName: "music.note.list")
                        }
                        .tag(SidebarItem.playlist(id))
                        .contextMenu { TidalPlaylistDownloadMenuItem(playlist: playlist) }
                    }
                }
            }
            .task(id: model.library.revision) { model.streaming.refreshTidalPlaylists(model.library.database) }
        }
    }
}

// MARK: - Search

/// Above the search results while TIDAL is on: search the library, or TIDAL's whole catalogue.
struct SearchScopeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            Text(verbatim: TidalWords.searchScope).font(Typeface.ui(12)).foregroundStyle(Palette.text3)
            Picker(TidalWords.searchScope, selection: $model.searchTidal) {
                Text(verbatim: TidalWords.library).tag(false)
                Text(verbatim: Tidal.name).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .background(Palette.window)
    }
}

/// Search across TIDAL's catalogue: artists, albums, songs. Nothing found is written to the library.
struct TidalSearchResultsView: View {
    @Environment(AppModel.self) private var model
    let query: String
    @State private var page: TidalSearchPage?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: String(localized: "\u{201C}\(query)\u{201D}", comment: "Search results title: the search text in quotation marks"),
                       meta: Tidal.name.uppercased()) {
                PlayShuffleButtons(disabled: page?.songs.isEmpty ?? true) { shuffled in model.playTidal(page?.songs ?? [], shuffled: shuffled) }
            }
            if let page, !page.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !page.artists.isEmpty {
                            TidalShelf(title: String(localized: "Artists"), count: page.artists.count) {
                                ForEach(page.artists) { TidalArtistTile(artist: $0).frame(width: 136) }
                            }
                        }
                        if !page.albums.isEmpty {
                            TidalShelf(title: String(localized: "Albums"), count: page.albums.count) {
                                ForEach(page.albums) { TidalAlbumCard(album: $0).frame(width: 150) }
                            }
                        }
                        if !page.songs.isEmpty {
                            TidalSectionTitle(title: String(localized: "Songs"), count: page.songs.count).padding(.top, 6)
                            TidalSongList(songs: page.songs, showsAlbum: true)
                        }
                    }
                    .padding(.bottom, 24)
                }
            } else {
                TidalPagePlaceholder(loading: page == nil && problem == nil, message: problem ?? (page == nil ? nil : TidalWords.nothing))
            }
        }
        .background(Palette.window)
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            page = nil
            problem = nil
            guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
            do {
                let found = try await provider.searchCatalogue(query)
                if !Task.isCancelled { page = found }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

// MARK: - Album page

/// An album from TIDAL's catalogue: its cover and songs, played without being added, and a heart that adds it to My Collection.
struct TidalAlbumView: View {
    @Environment(AppModel.self) private var model
    let albumID: String
    @State private var page: TidalAlbumPage?
    @State private var problem: String?
    @State private var changing = false
    @State private var heartProblem: String?

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(page).padding(24)
                        Hairline()
                        TidalSongList(songs: page.songs, showsAlbum: false).padding(.vertical, 8)
                    }
                }
            } else {
                TidalPagePlaceholder(loading: problem == nil, message: problem)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.window)
        .task(id: albumID) { await load() }
    }

    private func header(_ page: TidalAlbumPage) -> some View {
        HStack(alignment: .bottom, spacing: 24) {
            TidalCoverView(uuid: page.album.cover, size: 220, cornerRadius: 8)
                .frame(width: 220, height: 220)
                .shadow(color: .black.opacity(0.45), radius: 16, y: 10)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: Tidal.name.uppercased()).font(Typeface.mono(10.5)).foregroundStyle(Palette.brass)
                Text(page.album.title).font(Typeface.serif(30, weight: .medium)).foregroundStyle(Palette.text).lineLimit(2)
                if let artist = page.album.artist {
                    Button {
                        if let id = page.album.artistID { model.openTidalArtist(id) }
                    } label: {
                        Text(artist).font(Typeface.ui(15)).foregroundStyle(Palette.text2)
                    }
                    .buttonStyle(.plain)
                    .disabled(page.album.artistID == nil)
                }
                Text(meta(page)).font(Typeface.mono(11)).foregroundStyle(Palette.text3)
                Text(verbatim: TidalWords.notInLibrary).font(Typeface.ui(12)).foregroundStyle(Palette.text3)
                HStack(spacing: 12) {
                    PlayShuffleButtons(disabled: page.songs.isEmpty) { shuffled in model.playTidal(page.songs, shuffled: shuffled) }
                    Button { Task { await setInCollection(!page.inCollection) } } label: {
                        Label(page.inCollection ? TidalWords.added : TidalWords.add, systemImage: page.inCollection ? "heart.fill" : "heart")
                    }
                    .buttonStyle(QuietButtonStyle())
                    .tint(Palette.brass)
                    .disabled(changing)
                    TidalAlbumDownloadButton(albumID: page.album.id)
                }
                .padding(.top, 8)
                if let heartProblem {
                    Text(heartProblem).font(Typeface.ui(12)).foregroundStyle(Palette.copper).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func meta(_ page: TidalAlbumPage) -> String {
        var parts: [String] = []
        if let year = page.album.year { parts.append("\(year)") }
        parts.append(String(localized: "\(page.songs.count) songs"))
        let (ceiling, limit) = model.streaming.tidalCeiling
        parts += TidalBadges.albumLine(page.album, ceiling: ceiling, limit: limit, immersive: model.tidalAtmosPlaysHere)
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
        do { page = try await provider.albumPage(albumID) } catch { problem = error.localizedDescription }
    }

    /// Hearts (or un-hearts) the album on TIDAL, then lists the collection again so the library has it.
    private func setInCollection(_ on: Bool) async {
        guard let (source, provider) = model.streaming.tidalAccount() else { return }
        changing = true
        defer { changing = false }
        heartProblem = nil
        do {
            try await provider.setStarred(on, albumID: albumID)
            page?.inCollection = on
            model.streaming.sync(source)
        } catch {
            heartProblem = error.localizedDescription
        }
    }
}

// MARK: - Artist page

struct TidalArtistView: View {
    @Environment(AppModel.self) private var model
    let artistID: String
    @State private var page: TidalArtistPage?
    @State private var problem: String?

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: 20) {
                            TidalCoverView(uuid: page.artist.picture, size: 120, cornerRadius: 60, symbol: "person")
                                .frame(width: 120, height: 120)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: Tidal.name.uppercased()).font(Typeface.mono(10.5)).foregroundStyle(Palette.brass)
                                Text(page.artist.name).font(Typeface.serif(30, weight: .medium)).foregroundStyle(Palette.text)
                                Text(verbatim: TidalWords.notInLibrary).font(Typeface.ui(12)).foregroundStyle(Palette.text3)
                                HStack(spacing: 12) {
                                    PlayShuffleButtons(disabled: page.topSongs.isEmpty) { shuffled in model.playTidal(page.topSongs, shuffled: shuffled) }
                                }
                                .padding(.top, 6)
                            }
                            Spacer()
                        }
                        .padding(24)
                        if !page.topSongs.isEmpty {
                            TidalSectionTitle(title: TidalWords.topSongs, count: page.topSongs.count)
                            TidalSongList(songs: page.topSongs, showsAlbum: true).padding(.bottom, 18)
                        }
                        if !page.albums.isEmpty {
                            TidalShelf(title: String(localized: "Albums"), count: page.albums.count) {
                                ForEach(page.albums) { TidalAlbumCard(album: $0).frame(width: 150) }
                            }
                        }
                        if !page.singles.isEmpty {
                            TidalShelf(title: TidalWords.singles, count: page.singles.count) {
                                ForEach(page.singles) { TidalAlbumCard(album: $0).frame(width: 150) }
                            }
                        }
                    }
                }
            } else {
                TidalPagePlaceholder(loading: problem == nil, message: problem)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.window)
        .task(id: artistID) {
            guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
            do { page = try await provider.artistPage(artistID) } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: - Pieces

struct TidalSectionTitle: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Typeface.serif(18)).foregroundStyle(Palette.text)
            Text("\(count)").font(Typeface.mono(10.5)).foregroundStyle(Palette.text3)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }
}

struct TidalShelf<Content: View>: View {
    let title: String
    let count: Int
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TidalSectionTitle(title: title, count: count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) { content }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
        }
    }
}

/// Loading, or a sentence where a page would be.
struct TidalPagePlaceholder: View {
    let loading: Bool
    let message: String?

    var body: some View {
        VStack(spacing: 10) {
            if loading { ProgressView().controlSize(.small) }
            if let message {
                Text(message).font(Typeface.ui(13)).foregroundStyle(Palette.text3).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A cover or an artist's picture from TIDAL, fetched without a token and kept in memory while the app runs. It is decoded
/// off the main thread at the size it is drawn, and views that ask for one picture together (a search's songs from one
/// album) share one fetch, so a list of songs with their covers scrolls without stalls.
struct TidalCoverView: View {
    @Environment(AppModel.self) private var model
    let uuid: String?
    let size: Int
    var cornerRadius: CGFloat = 6
    var symbol = "music.note"
    @State private var image: NSImage?

    @MainActor private static let cache = NSCache<NSString, NSImage>()
    @MainActor private static var loading: [NSString: Task<NSImage?, Never>] = [:]

    var body: some View {
        let shown = image ?? uuid.flatMap { Self.cache.object(forKey: Self.key($0, size)) }
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius).fill(Palette.surface)
            if let shown {
                Image(nsImage: shown).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: symbol).font(.system(size: CGFloat(size) / (size < 60 ? 2.4 : 5))).foregroundStyle(Palette.text3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Palette.hairline))
        .accessibilityHidden(true)
        .task(id: uuid) {
            guard let uuid else { return }
            let key = Self.key(uuid, size)
            if let kept = Self.cache.object(forKey: key) { image = kept; return }
            if let pending = Self.loading[key] {
                if let picture = await pending.value, !Task.isCancelled { image = picture }
                return
            }
            // TIDAL's covers come in fixed sizes: the smallest that is at least as sharp as the place it is drawn in.
            let pixels = [160, 320, 640, 1280].first { $0 >= size * 2 } ?? 1280
            guard let (_, provider) = model.streaming.tidalAccount() else { return }
            let points = CGFloat(size)
            let task = Task<NSImage?, Never> {
                guard let data = try? await provider.cover(uuid, size: pixels) else { return nil }
                return await Task.detached(priority: .userInitiated) { () -> NSImage? in
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: Int(points * 2),
                              kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                          ] as CFDictionary) else { return nil }
                    return NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) / 2, height: CGFloat(picture.height) / 2))
                }.value
            }
            Self.loading[key] = task
            let picture = await task.value
            Self.loading[key] = nil
            guard let picture else { return }
            Self.cache.setObject(picture, forKey: key)
            if !Task.isCancelled { image = picture }
        }
    }

    private static func key(_ uuid: String, _ size: Int) -> NSString { "\(uuid)@\(size)" as NSString }
}

struct TidalAlbumCard: View {
    @Environment(AppModel.self) private var model
    let album: TidalCatalogueAlbum
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TidalCoverView(uuid: album.cover, size: 150)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.45), radius: 13, y: 10)
                .scaleEffect(hovering ? 1.015 : 1)
            Text(album.title).font(Typeface.serif(14)).foregroundStyle(Palette.text).lineLimit(1).padding(.top, 10)
            Text(album.artist ?? "").font(Typeface.ui(12)).foregroundStyle(Palette.text2).lineLimit(1).padding(.top, 2)
            let (ceiling, limit) = model.streaming.tidalCeiling
            let tier = TidalBadges.tier(album.quality, ceiling: ceiling, limit: limit, atmosOnly: album.atmosOnly)
            Text(([album.year.map { "\($0)" }, tier.map(TidalWords.badge), album.hasAtmos ? "ATMOS" : nil].compactMap { $0 }).joined(separator: " · "))
                .font(Typeface.mono(10)).foregroundStyle(tier == .max ? Palette.brass : Palette.text3).padding(.top, 5)
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onTapGesture { model.openTidalAlbum(album.id) }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in model.openTidalAlbum(album.id); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.artist ?? "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openTidalAlbum(album.id) }
    }
}

struct TidalArtistTile: View {
    @Environment(AppModel.self) private var model
    let artist: TidalCatalogueArtist

    var body: some View {
        VStack(spacing: 10) {
            TidalCoverView(uuid: artist.picture, size: 136, cornerRadius: 68, symbol: "person")
                .frame(width: 136, height: 136)
            Text(artist.name).font(Typeface.ui(13, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openTidalArtist(artist.id) }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in model.openTidalArtist(artist.id); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(artist.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openTidalArtist(artist.id) }
    }
}

/// A list of TIDAL songs: number, title and artist, album, the best TIDAL lists, length. Double-click (or Return) plays from it.
struct TidalSongList: View {
    @Environment(AppModel.self) private var model
    let songs: [StreamedSong]
    let showsAlbum: Bool

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                TidalSongRow(song: song, number: showsAlbum ? index + 1 : (song.trackNumber ?? index + 1), showsAlbum: showsAlbum,
                             playing: model.player.current?.track.streamRef?.id == song.id) {
                    model.playTidal(songs, startAt: index)
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct TidalSongRow: View {
    @Environment(AppModel.self) private var model
    let song: StreamedSong
    let number: Int
    let showsAlbum: Bool
    let playing: Bool
    let play: () -> Void
    @State private var hovering = false
    /// The side of a song's cover, in points: within the row's 40.
    static let coverSide = 30

    var body: some View {
        let (ceiling, limit) = model.streaming.tidalCeiling
        let badge = TidalBadges.song(song, ceiling: ceiling, limit: limit, immersive: model.tidalAtmosPlaysHere)
        HStack(spacing: 12) {
            ZStack {
                if playing {
                    PlayingBars(active: model.player.isPlaying)
                } else if hovering {
                    Button(action: play) { Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(Palette.brass) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Play"))
                } else {
                    Text("\(number)").font(Typeface.mono(11)).foregroundStyle(Palette.text3)
                }
            }
            .frame(width: 24)
            // Search's and an artist's songs come from many albums: each shows its cover (View › Covers in Song Lists).
            if showsAlbum, model.settings.songListCovers {
                TidalCoverView(uuid: song.coverArt, size: Self.coverSide, cornerRadius: 3)
                    .frame(width: CGFloat(Self.coverSide), height: CGFloat(Self.coverSide))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(Typeface.ui(13)).foregroundStyle(playing ? Palette.brassHi : Palette.text).lineLimit(1)
                if let artist = song.artist { Text(artist).font(Typeface.ui(11.5)).foregroundStyle(Palette.text2).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsAlbum, let album = song.album {
                Text(album).font(Typeface.ui(12)).foregroundStyle(Palette.text2).lineLimit(1).frame(maxWidth: 260, alignment: .leading)
            }
            Text(verbatim: badge ?? "")
                .font(Typeface.mono(9.5, weight: .semibold))
                .foregroundStyle(badge == "MAX" || badge == "ATMOS" ? Palette.brass : Palette.text3)
                .frame(width: 72, alignment: .trailing)
            StreamMarkView(name: Tidal.name)
            Text(Duration.seconds(song.duration).formatted(.time(pattern: .minuteSecond)))
                .font(Typeface.mono(11)).foregroundStyle(Palette.text3).frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Palette.surface.opacity(0.7) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: play)
        .contextMenu { TidalSongDownloadMenuItem(songID: song.id) }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return]) { _ in play(); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([song.title, song.artist, badge == "ATMOS" ? "Dolby Atmos" : badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Play"), play)
    }
}
