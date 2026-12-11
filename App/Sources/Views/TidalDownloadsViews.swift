//
// Vespertine (this fork): TIDAL downloads on screen. The sidebar's Downloads row (a ring while the queue runs), its page (the
// queue, then the downloaded albums from the downloads folder), Settings' downloads rows, and Download in the menus of TIDAL
// songs, albums and playlists. None of it shows while TIDAL is off.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import SwiftUI
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

enum TidalDownloadWords {
    static var downloads: String { String(localized: "Downloads", comment: "TIDAL sidebar and page: songs downloaded from TIDAL for offline play.") }
    static var download: String { String(localized: "Download", comment: "A menu item or button: download TIDAL songs for offline play.") }
    static var downloadAlbum: String { String(localized: "Download Album", comment: "A TIDAL album page: download every song of the album.") }
    static var empty: String {
        String(localized: "Downloaded songs are kept in your downloads folder and play offline. Choose Download on a TIDAL song, album or playlist.",
               comment: "The TIDAL Downloads page with nothing downloaded.")
    }
}

// MARK: - Sidebar

struct TidalDownloadsSidebarRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Label {
            HStack {
                Text(verbatim: TidalDownloadWords.downloads).lineLimit(1)
                Spacer(minLength: 4)
                TidalDownloadsBadge(progress: TidalDownloadProgress(items: model.tidalDownloads.downloader.items))
            }
        } icon: {
            Image(systemName: "arrow.down.circle")
        }
        .tag(SidebarItem.tidalExtra(.downloads))
        .contextMenu { Button("Show in Finder") { model.tidalDownloads.showInFinder() } }
    }
}

/// The fork's TIDAL pages, by the sidebar's choice.
struct TidalExtraView: View {
    let page: TidalExtraPage

    var body: some View {
        switch page {
        case .mixes: TidalMixesView()
        case .newReleases: TidalNewReleasesView()
        case .downloads: TidalDownloadsView()
        }
    }
}

// MARK: - Page

struct TidalDownloadsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloads = model.tidalDownloads
        let items = downloads.downloader.items
        let progress = TidalDownloadProgress(items: items)
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: TidalDownloadWords.downloads, meta: progress.summary) {
                if items.contains(where: { $0.isFinished }) {
                    Button(String(localized: "Clear Finished", comment: "TIDAL Downloads: takes finished and failed songs off the list.")) {
                        downloads.downloader.clearFinished()
                    }
                    .buttonStyle(QuietButtonStyle(compact: true))
                }
                Button("Show in Finder") { downloads.showInFinder() }
                    .buttonStyle(QuietButtonStyle(compact: true))
            }
            if !items.isEmpty {
                List {
                    ForEach(items) { item in TidalDownloadRow(item: item) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(height: downloads.source == nil ? nil : min(CGFloat(items.count) * 44 + 12, 230))
                Hairline()
            }
            if let source = downloads.source, let id = source.id {
                AlbumsGridView(scope: .sidebar(.folder(id, source.path)),
                               title: String(localized: "Downloaded", comment: "TIDAL Downloads page: the albums in the downloads folder."))
            } else if items.isEmpty {
                Text(verbatim: TidalDownloadWords.empty)
                    .font(Typeface.ui(13)).foregroundStyle(Palette.text3)
                    .frame(maxWidth: 420).padding(24)
                Spacer()
            }
        }
        .background(Palette.window)
    }
}

extension TidalDownloader.Item {
    var isFinished: Bool {
        switch state {
        case .done, .failed: true
        default: false
        }
    }
}

struct TidalDownloadRow: View {
    @Environment(AppModel.self) private var model
    let item: TidalDownloader.Item

    var body: some View {
        HStack(spacing: 12) {
            TidalCoverView(uuid: cover, size: 34, cornerRadius: 4)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(Typeface.ui(13)).foregroundStyle(Palette.text).lineLimit(1)
                Text(verbatim: subtitle).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3).lineLimit(1)
            }
            Spacer()
            switch item.state {
            case .queued:
                Text("WAITING", comment: "TIDAL Downloads: a song waiting its turn.").font(Typeface.mono(9, weight: .semibold)).foregroundStyle(Palette.text3)
            case .downloading(let fraction):
                ProgressView(value: fraction).progressViewStyle(.linear).tint(Palette.brass).frame(width: 120)
            case .paused(let reason):
                Image(systemName: "clock").foregroundStyle(Palette.text3).help(reason)
                Text(verbatim: reason).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3).lineLimit(1)
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.copper)
                Text(verbatim: reason).font(Typeface.ui(11.5)).foregroundStyle(Palette.text2).lineLimit(1).help(reason)
            case .done(let url):
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(QuietButtonStyle(compact: true))
            }
            if !item.isFinished || { if case .failed = item.state { true } else { false } }() {
                Button { model.tidalDownloads.downloader.cancel(item: item.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(Palette.text3)
                    .help(String(localized: "Remove from Downloads", comment: "TIDAL Downloads: takes a song off the queue."))
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    private var cover: String? {
        item.album?.cover ?? item.track?.album?.cover
    }

    private var title: String {
        switch item.kind {
        case .track(let track): TidalDownloader.displayTitle(track)
        case .song: String(localized: "Song", comment: "TIDAL Downloads: a song whose details are still being read.")
        case .album: item.album?.title ?? String(localized: "Album", comment: "TIDAL Downloads: an album whose songs are still being read.")
        case .playlist: String(localized: "Playlist", comment: "TIDAL Downloads: a playlist whose songs are still being read.")
        }
    }

    private var subtitle: String {
        switch item.kind {
        case .track: item.artistLine ?? ""
        case .song: ""
        case .album: String(localized: "Reading the album’s songs", comment: "TIDAL Downloads: an album being read.")
        case .playlist: String(localized: "Reading the playlist’s songs", comment: "TIDAL Downloads: a playlist being read.")
        }
    }
}

/// What the downloads queue is doing, for its page and the sidebar's ring.
struct TidalDownloadProgress {
    let items: [TidalDownloader.Item]

    /// Songs still to download (waiting, downloading or paused).
    var remaining: Int {
        items.filter { switch $0.state { case .queued, .downloading, .paused: true; default: false } }.count
    }

    var failed: Int { items.filter { if case .failed = $0.state { true } else { false } }.count }

    /// How far the run is: finished songs, plus the part of the one downloading, over all that aren't failed.
    var fraction: Double {
        let counted = items.filter { if case .failed = $0.state { false } else { true } }
        guard !counted.isEmpty else { return 0 }
        let done = counted.reduce(0.0) { sum, item in
            switch item.state {
            case .done: sum + 1
            case .downloading(let part): sum + part
            default: sum
            }
        }
        return done / Double(counted.count)
    }

    /// Why the queue waits on TIDAL, when it does.
    var pausedReason: String? {
        items.lazy.compactMap { if case .paused(let reason) = $0.state { reason } else { nil } }.first
    }

    var summary: String {
        if items.isEmpty { return String(localized: "Nothing downloading", comment: "TIDAL Downloads page with an empty queue.") }
        let parts = [remaining > 0 ? String(localized: "To download: \(remaining)", comment: "TIDAL Downloads: songs left.") : nil,
                     failed > 0 ? String(localized: "Failed: \(failed)", comment: "TIDAL Downloads: songs that couldn't be downloaded.") : nil]
            .compactMap { $0 }
        return parts.isEmpty ? String(localized: "Downloaded: \(items.count)", comment: "TIDAL Downloads: songs finished.") : parts.joined(separator: " · ")
    }
}

/// The sidebar's Downloads row: a ring and the songs left while the queue runs, a clock while it waits on TIDAL.
struct TidalDownloadsBadge: View {
    let progress: TidalDownloadProgress

    var body: some View {
        if let reason = progress.pausedReason {
            Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.text3).help(reason)
        } else if progress.remaining > 0 {
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Palette.hairlineStrong, lineWidth: 2)
                    Circle().trim(from: 0, to: max(0.02, progress.fraction))
                        .stroke(Palette.brass, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                Text(progress.remaining.formatted()).font(Typeface.mono(10.5)).foregroundStyle(Palette.text3).fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("To download: \(progress.remaining)", comment: "TIDAL Downloads: songs left, for VoiceOver."))
        }
    }
}

// MARK: - Menus and buttons

/// Download in a song row's menu, for the TIDAL songs among `tracks` that have no file yet.
struct TidalDownloadMenuItems: View {
    @Environment(AppModel.self) private var model
    let tracks: [Track]

    var body: some View {
        let downloads = model.tidalDownloads
        if downloads.isAvailable {
            let ids = downloads.songIDs(tracks)
            if !ids.isEmpty {
                Button(TidalDownloadWords.download) { downloads.download(songIDs: ids) }
            }
        }
        if tracks.count == 1, let track = tracks.first { TidalRadioMenuItem(track: track) }
    }
}

/// Download in the menu of a TIDAL catalogue song (search, album and artist pages).
struct TidalSongDownloadMenuItem: View {
    @Environment(AppModel.self) private var model
    let song: StreamedSong

    var body: some View {
        if model.tidalDownloads.isAvailable {
            Button(TidalDownloadWords.download) { model.tidalDownloads.download(songIDs: [song.id]) }
        }
        TidalRadioMenuItem(song: song)
    }
}

/// Download on a TIDAL album page.
struct TidalAlbumDownloadButton: View {
    @Environment(AppModel.self) private var model
    let albumID: String

    var body: some View {
        if model.tidalDownloads.isAvailable {
            Button { model.tidalDownloads.download(album: albumID) } label: {
                Label(TidalDownloadWords.downloadAlbum, systemImage: "arrow.down.circle")
            }
            .buttonStyle(QuietButtonStyle())
            .tint(Palette.brass)
        }
    }
}

/// Download in the menu of a TIDAL playlist in the sidebar: its songs that have no file yet.
struct TidalPlaylistDownloadMenuItem: View {
    @Environment(AppModel.self) private var model
    let playlist: Playlist

    var body: some View {
        if model.tidalDownloads.isAvailable {
            Button(TidalDownloadWords.download) {
                model.tidalDownloads.download(songIDs: model.tidalDownloads.songIDs(model.library.tracks(in: playlist)))
            }
        }
    }
}

// MARK: - Settings

/// Settings › Library › TIDAL: where downloads go and whether they join the library.
struct TidalDownloadsSettingsRows: View {
    @Environment(AppModel.self) private var model

    static var addsToLibraryTitle: String {
        String(localized: "Add downloads folder to the library", comment: "Settings, TIDAL: downloaded songs join the library.")
    }

    var body: some View {
        @Bindable var downloads = model.tidalDownloads
        LabeledContent(String(localized: "Downloads folder", comment: "Settings, TIDAL: where downloaded songs are written.")) {
            HStack {
                Button((downloads.folderPath as NSString).abbreviatingWithTildeInPath) { downloads.showInFinder() }
                    .buttonStyle(.link)
                Button(String(localized: "Choose…", comment: "Settings, TIDAL: choose the downloads folder.")) { downloads.chooseFolder() }
            }
        }
        Toggle(Self.addsToLibraryTitle, isOn: $downloads.addsToLibrary)
            .accessibilityLabel(Self.addsToLibraryTitle)
        Text("Only what you download is kept, at your quality above. A downloaded song and its TIDAL copy are one song: the file plays, offline too.",
             comment: "Settings, TIDAL: what downloads keep.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Settings › Library › TIDAL: what waits to be sent to TIDAL, and the last thing worth saying about a write.
struct TidalSyncStatusRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sync = model.tidalSync
        if sync.pending > 0 {
            LabeledContent(String(localized: "Changes to send", comment: "Settings, TIDAL: playlist edits and hearts not sent to TIDAL yet.")) {
                HStack {
                    Text(sync.pending.formatted()).monospacedDigit()
                    Button(String(localized: "Send Now", comment: "Settings, TIDAL: send waiting changes now.")) { sync.drainSoon() }
                }
            }
            if let waiting = sync.waiting { Text(verbatim: waiting).font(.caption).foregroundStyle(.secondary) }
        }
        if let notice = sync.notice { Text(verbatim: notice).font(.caption).foregroundStyle(.secondary) }
        Text("Edits to your TIDAL playlists and hearts are sent to TIDAL, in order. Made offline, they wait and are sent once TIDAL can be reached.",
             comment: "Settings, TIDAL: what the sync sends.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
