//
// Vespertine (this fork): TIDAL downloads in the app. The one downloader, the folder it writes to (~/Music/Vespertine/TIDAL by
// default) and whether that folder is a library folder, so downloaded files join the library and are linked to their TIDAL
// songs by the library's copy links (ISRC, then tags): the file plays, and TIDAL's copy when the file is gone. Downloads run
// only while TIDAL is on and signed in to, and only when the listener asks; with TIDAL off nothing here is shown or sent.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Observation
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

/// The fork's pages in the sidebar's TIDAL section.
enum TidalExtraPage: String, Hashable {
    case mixes, newReleases, downloads
}

@MainActor
@Observable
final class TidalDownloadsModel {
    let downloader: TidalDownloader
    /// Where downloads are written.
    var folderPath: String {
        didSet {
            guard folderPath != oldValue else { return }
            if persists { defaults.set(folderPath, forKey: Self.folderKey) }
            downloader.folder = folderURL
            addFolderToLibraryIfAsked()
        }
    }
    /// The downloads folder is a library folder (referenced in place), so downloaded songs are in the library.
    var addsToLibrary: Bool {
        didSet {
            guard addsToLibrary != oldValue else { return }
            if persists { defaults.set(addsToLibrary, forKey: Self.addsKey) }
            addFolderToLibraryIfAsked()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// A QA run on a test library writes nothing to the listener's settings.
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    static let folderKey = "tidalDownloadsFolder", addsKey = "tidalAddDownloadsToLibrary"

    init(defaults: UserDefaults, dataDirectory: URL, isolated: Bool) {
        self.defaults = defaults
        persists = !isolated
        let path = isolated ? dataDirectory.appendingPathComponent("TIDAL Downloads", isDirectory: true).path
            : defaults.string(forKey: Self.folderKey) ?? TidalDownloader.defaultFolder.path
        folderPath = path
        addsToLibrary = isolated ? true : (defaults.object(forKey: Self.addsKey) as? Bool ?? true)
        downloader = TidalDownloader(provider: nil, folder: URL(fileURLWithPath: path, isDirectory: true))
    }

    var folderURL: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    /// The library folder the downloads are in, when it is one.
    var source: LibrarySource? {
        let path = folderURL.standardizedFileURL.path
        return model?.library.sources.first { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }
    }

    /// Called once the app model is made: follows TIDAL's switch and account from then on.
    func start(_ model: AppModel) {
        self.model = model
        downloader.onDownloaded = { [weak self] _ in self?.scanSoon() }
        watch()
    }

    /// Hands the downloader the signed-in account's provider and the listener's quality whenever they change; with TIDAL off
    /// or signed out it has none, and the queue waits.
    private func watch() {
        withObservationTracking { attach() } onChange: {
            Task { @MainActor [weak self] in self?.watch() }
        }
    }

    private func attach() {
        guard let streaming = model?.streaming else { return }
        let provider = streaming.isOn(Tidal.providerID) ? streaming.tidalAccount()?.provider : nil
        downloader.ceiling = streaming.quality(Tidal.providerID) ?? .max
        downloader.use(provider: provider)
    }

    /// Whether Download is offered: TIDAL on, with an account.
    var isAvailable: Bool { model?.streaming.tidalShown == true }

    // MARK: Asking

    func download(songIDs ids: [String]) {
        guard isAvailable, !ids.isEmpty else { return }
        prepare()
        downloader.enqueue(songs: ids)
    }

    func download(album id: String) {
        guard isAvailable else { return }
        prepare()
        Task { await downloader.enqueue(album: id) }
    }

    /// The TIDAL songs among library rows that have no file copy yet.
    func songIDs(_ tracks: [Track]) -> [String] {
        guard let model else { return [] }
        return tracks.compactMap { track -> String? in
            guard let ref = track.streamRef, ref.provider == Tidal.providerID else { return nil }
            if let partner = model.library.copyPartner(of: track), !partner.isStreamed { return nil }
            return ref.id
        }
    }

    private func prepare() {
        attach()
        addFolderToLibraryIfAsked()
    }

    // MARK: The library

    /// The downloads folder (made if needed) becomes a library folder, referenced in place. Turning the setting off leaves a
    /// folder already added.
    func addFolderToLibraryIfAsked() {
        guard addsToLibrary, isAvailable, let library = model?.library, source == nil else { return }
        let url = folderURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Task { await library.addFolders([url], mode: .reference, managedRoot: url) }
    }

    /// Scans the downloads folder a moment after the last file arrived (an album is one scan, not one per song).
    private func scanSoon() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let library = self.model?.library, let source = self.source else { return }
            await library.scan(source)
        }
    }

    func showInFinder() {
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folderURL])
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folderURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folderPath = url.path
    }
}
