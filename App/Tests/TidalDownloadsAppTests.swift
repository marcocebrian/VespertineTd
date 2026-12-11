// Vespertine (this fork): TIDAL downloads in the app. Off is off: without TIDAL on and an account, Download is not offered
// and asking queues nothing and adds no folder. The folder and the library switch are kept; a test library's run keeps
// nothing in the listener's settings.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL downloads in the app", .serialized) @MainActor
struct TidalDownloadsAppTests {
    private func scratch() throws -> (root: URL, defaults: UserDefaults, suite: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-tidal-downloads-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("defaults.plist").path
        return (root, try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("TIDAL off: Download isn't offered, and asking queues nothing and makes no folder")
    func offIsOff() throws {
        let (root, defaults, suite) = try scratch()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let downloads = TidalDownloadsModel(defaults: defaults, dataDirectory: root, isolated: false)
        downloads.folderPath = root.appendingPathComponent("Downloads").path
        #expect(!downloads.isAvailable)
        downloads.download(songIDs: ["99900001"])
        downloads.download(album: "88800001")
        #expect(downloads.downloader.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: downloads.folderPath))
    }

    @Test("The folder and the library switch are kept; by default ~/Music/Vespertine/TIDAL, in the library")
    func keptSettings() throws {
        let (root, defaults, suite) = try scratch()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let first = TidalDownloadsModel(defaults: defaults, dataDirectory: root, isolated: false)
        #expect(first.folderPath == TidalDownloader.defaultFolder.path)
        #expect(first.addsToLibrary)
        first.folderPath = "/Volumes/Music/TIDAL"
        first.addsToLibrary = false
        #expect(first.downloader.folder.path == "/Volumes/Music/TIDAL")
        let again = TidalDownloadsModel(defaults: defaults, dataDirectory: root, isolated: false)
        #expect(again.folderPath == "/Volumes/Music/TIDAL")
        #expect(!again.addsToLibrary)
    }

    @Test("A run on a test library downloads into it and writes nothing to the settings")
    func isolatedRun() throws {
        let (root, defaults, suite) = try scratch()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let downloads = TidalDownloadsModel(defaults: defaults, dataDirectory: root, isolated: true)
        #expect(downloads.folderPath.hasPrefix(root.path))
        downloads.folderPath = "/tmp/elsewhere"
        #expect(defaults.string(forKey: TidalDownloadsModel.folderKey) == nil)
    }
}
