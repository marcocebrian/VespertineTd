//
// Vespertine (this fork): My Mixes and New Releases in the sidebar's TIDAL section. Read when opened, written nowhere: a mix's
// songs play without being added to the library, and a new release opens TIDAL's album page.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import SwiftUI
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

enum TidalMixWords {
    static var mixes: String { String(localized: "My Mixes", comment: "TIDAL sidebar and page: the mixes TIDAL makes for the account.") }
    static var newReleases: String { String(localized: "New Releases", comment: "TIDAL sidebar and page: new albums of the artists the account has hearted.") }
    static var noMixes: String { String(localized: "TIDAL has no mixes for this account yet.", comment: "My Mixes with nothing in it.") }
    static var noReleases: String {
        String(localized: "No new albums in the last six months from the artists you’ve hearted on TIDAL.", comment: "New Releases with nothing in it.")
    }
}

/// The fork's rows in the sidebar's TIDAL section.
struct TidalExtraSidebarRows: View {
    var body: some View {
        Label(TidalMixWords.mixes, systemImage: "square.stack").tag(SidebarItem.tidalExtra(.mixes))
        Label(TidalMixWords.newReleases, systemImage: "sparkles").tag(SidebarItem.tidalExtra(.newReleases))
        TidalDownloadsSidebarRow()
    }
}

// MARK: - My Mixes

struct TidalMixesView: View {
    @Environment(AppModel.self) private var model
    @State private var mixes: [TidalMix]?
    @State private var problem: String?
    @State private var open: TidalMix?

    var body: some View {
        Group {
            if let open {
                TidalMixView(mix: open) { self.open = nil }.id(open.id)
            } else if let mixes, !mixes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        PageHeader(title: TidalMixWords.mixes, meta: String(localized: "Mixes: \(mixes.count)", comment: "My Mixes: how many.")) { EmptyView() }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                            ForEach(mixes) { mix in TidalMixCard(mix: mix) { open = mix } }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                    }
                }
            } else {
                TidalPagePlaceholder(loading: mixes == nil && problem == nil, message: problem ?? (mixes == nil ? nil : TidalMixWords.noMixes))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.window)
        .task {
            guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
            do { mixes = try await provider.mixes() } catch { problem = error.localizedDescription }
        }
    }
}

struct TidalMixCard: View {
    let mix: TidalMix
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TidalMixCover(mix: mix, size: 400)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.45), radius: 13, y: 10)
                .scaleEffect(hovering ? 1.015 : 1)
            Text(mix.title).font(Typeface.serif(14)).foregroundStyle(Palette.text).lineLimit(1).padding(.top, 10)
            if let subtitle = mix.subTitle {
                Text(subtitle).font(Typeface.ui(12)).foregroundStyle(Palette.text2).lineLimit(2).padding(.top, 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onTapGesture(perform: open)
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in open(); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mix.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }
}

/// A mix's cover, fetched from TIDAL without a token and kept in memory while the app runs.
struct TidalMixCover: View {
    @Environment(AppModel.self) private var model
    let mix: TidalMix
    let size: Int
    @State private var image: NSImage?

    private static let cache = NSCache<NSURL, NSImage>()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Palette.surface)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "square.stack").font(.system(size: 26)).foregroundStyle(Palette.text3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: mix.id) {
            guard let url = mix.imageURL(minimumWidth: size) else { return }
            if let cached = Self.cache.object(forKey: url as NSURL) { image = cached; return }
            guard let (_, provider) = model.streaming.tidalAccount(), let data = try? await provider.mixCover(url),
                  let made = NSImage(data: data) else { return }
            Self.cache.setObject(made, forKey: url as NSURL)
            image = made
        }
    }
}

/// One mix's songs, with a way back to My Mixes.
struct TidalMixView: View {
    @Environment(AppModel.self) private var model
    let mix: TidalMix
    let back: () -> Void
    @State private var songs: [StreamedSong]?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: back) { Label(TidalMixWords.mixes, systemImage: "chevron.left") }
                    .buttonStyle(QuietButtonStyle(compact: true))
                    .padding([.horizontal, .top], 24)
                HStack(alignment: .center, spacing: 20) {
                    TidalMixCover(mix: mix, size: 400).frame(width: 150, height: 150)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: Tidal.name.uppercased()).font(Typeface.mono(10.5)).foregroundStyle(Palette.brass)
                        Text(mix.title).font(Typeface.serif(30, weight: .medium)).foregroundStyle(Palette.text)
                        if let subtitle = mix.subTitle { Text(subtitle).font(Typeface.ui(13)).foregroundStyle(Palette.text2) }
                        Text(verbatim: TidalWords.notInLibrary).font(Typeface.ui(12)).foregroundStyle(Palette.text3)
                        HStack(spacing: 12) {
                            PlayShuffleButtons(disabled: songs?.isEmpty ?? true) { shuffled in model.playTidal(songs ?? [], shuffled: shuffled) }
                            if model.tidalDownloads.isAvailable, let songs, !songs.isEmpty {
                                Button { model.tidalDownloads.download(songIDs: songs.map(\.id)) } label: {
                                    Label(TidalDownloadWords.download, systemImage: "arrow.down.circle")
                                }
                                .buttonStyle(QuietButtonStyle())
                                .tint(Palette.brass)
                            }
                        }
                        .padding(.top, 6)
                    }
                    Spacer()
                }
                .padding(24)
                if let songs {
                    TidalSongList(songs: songs, showsAlbum: true).padding(.bottom, 18)
                } else {
                    TidalPagePlaceholder(loading: problem == nil, message: problem).frame(height: 200)
                }
            }
        }
        .task(id: mix.id) {
            guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
            do { songs = try await provider.mixSongs(mix.id) } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: - New Releases

struct TidalNewReleasesView: View {
    @Environment(AppModel.self) private var model
    @State private var albums: [TidalCatalogueAlbum]?
    @State private var problem: String?

    var body: some View {
        Group {
            if let albums, !albums.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        PageHeader(title: TidalMixWords.newReleases, meta: String(localized: "\(albums.count) albums", comment: "New Releases: how many.")) { EmptyView() }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                            ForEach(albums) { TidalAlbumCard(album: $0) }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                    }
                }
            } else {
                TidalPagePlaceholder(loading: albums == nil && problem == nil, message: problem ?? (albums == nil ? nil : TidalMixWords.noReleases))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.window)
        .task {
            guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
            do { albums = try await provider.newReleases() } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: - Track Radio

extension AppModel {
    /// Track Radio from a TIDAL song: the song itself first (the library's row when there is one, so a file plays as a file),
    /// then songs like it as TIDAL picks them, played without being added to the library.
    func startTidalRadio(songID: String, seed: Track? = nil, seedSong: StreamedSong? = nil) {
        guard let (source, provider) = streaming.tidalAccount(), let account = source.streamedAccount?.account else { return }
        Task {
            do {
                let radio = try await provider.trackRadio(songID)
                var songs = radio
                var first: [Track] = []
                if let seed {
                    first = [seed]
                } else {
                    let head: StreamedSong
                    if let seedSong { head = seedSong } else { head = try await provider.song(songID) }
                    songs.insert(head, at: 0)
                }
                guard !songs.isEmpty || !first.isEmpty else { return }
                let tracks = songs.map { $0.transientTrack(provider: Tidal.providerID, account: account, sourceID: source.id) }
                player.play(first + tracks, startAt: 0, shuffled: false)
                let covers = catalogueCovers
                await covers.remember(songs, as: tracks, startAt: 0) { try? await provider.cover($0, size: 640) }
            } catch {
                tidalSync.say(String(localized: "Track Radio couldn’t start: \(error.localizedDescription)",
                                     comment: "TIDAL Track Radio failed; the value is the reason."))
            }
        }
    }
}

/// Start Track Radio, in the menu of a song with a TIDAL id (a TIDAL song, or a file with a TIDAL copy).
struct TidalRadioMenuItem: View {
    @Environment(AppModel.self) private var model
    var track: Track? = nil
    var song: StreamedSong? = nil

    static var title: String { String(localized: "Start Track Radio", comment: "A song's menu: play songs like it, picked by TIDAL.") }

    var body: some View {
        if model.streaming.tidalShown {
            if let song {
                Button(Self.title) { model.startTidalRadio(songID: song.id, seedSong: song) }
            } else if let track, let id = Self.tidalID(track, model: model) {
                Button(Self.title) { model.startTidalRadio(songID: id, seed: track) }
            }
        }
    }

    /// The TIDAL id of a library row: its own, or its TIDAL copy's.
    @MainActor static func tidalID(_ track: Track, model: AppModel) -> String? {
        if let ref = track.streamRef, ref.provider == Tidal.providerID { return ref.id }
        if let ref = model.library.copyPartner(of: track)?.streamRef, ref.provider == Tidal.providerID { return ref.id }
        return nil
    }
}
