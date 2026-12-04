//
// Vespertine: the sidebar's folder tree (#526): each source's folders, nested, and a folder's page listing the albums
// in it and below it, kept up to date as the library changes.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Folder tree in the sidebar", .serialized) @MainActor
struct FolderTreeAppTests {
    private func until(_ condition: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(90)
        while !condition() {
            if Date() > end { return condition() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// A library with a source at /Volumes/QA/Music holding songs (their files don't exist; nothing is scanned or played).
    private func library() throws -> (LibraryStore, URL, Int64) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-app-foldertree-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = try LibraryStore(dataDirectory: root, automaticScanning: { false })
        let source = try library.database.addSource(LibrarySource(path: "/Volumes/QA/Music", mode: .reference, isOnline: false))
        let songs: [(String, String, String)] = [
            ("Jazz/The Vesper Quartet/Downstairs/01 Intro.flac", "The Vesper Quartet", "Downstairs"),
            ("Jazz/The Vesper Quartet/Downstairs/02 Stairs.flac", "The Vesper Quartet", "Downstairs"),
            ("Jazz/The Vesper Quartet/Night Moves/CD 1/01 Dusk.flac", "The Vesper Quartet", "Night Moves"),
            ("Jazz/The Vesper Quartet/Night Moves/CD 2/01 Dawn.flac", "The Vesper Quartet", "Night Moves"),
            ("Rock/Static Lines/First/01 Spark.flac", "Static Lines", "First"),
        ]
        try library.database.writer.write { db in
            for (path, artist, album) in songs {
                var track = Track.transient(location: "/Volumes/QA/Music/\(path)", title: (path as NSString).lastPathComponent,
                                            artist: artist, album: album, duration: 200)
                track.sourceId = source.id
                track.filePath = track.location
                track.codec = "FLAC"
                track.isLossless = true
                track.sampleRate = 44_100
                track.bitDepth = 16
                try track.insert(db)
            }
        }
        return (library, root, try #require(source.id))
    }

    @Test("Each source's folders are listed nested, and a folder's page lists the albums in it and below it")
    func foldersAndTheirAlbums() async throws {
        let (library, root, id) = try library()
        defer { removeScratch(root) }
        #expect(await until { library.folderTrees[id]?.node(at: "/Volumes/QA/Music/Jazz/The Vesper Quartet/Night Moves/CD 2") != nil })
        #expect(await until { library.albums.count == 3 })
        let tree = try #require(library.folderTrees[id])
        #expect(tree.children(of: "/Volumes/QA/Music").map(\.name) == ["Jazz", "Rock"])
        #expect(tree.root.tracks == 5)
        #expect(library.albums(inFolder: "/Volumes/QA/Music/Jazz", source: id).map(\.title).sorted() == ["Downstairs", "Night Moves"])
        #expect(library.albums(inFolder: "/Volumes/QA/Music/Jazz/The Vesper Quartet/Night Moves/CD 1", source: id).map(\.title) == ["Night Moves"])
        #expect(library.albums(inFolder: "/Volumes/QA/Music/Rock", source: id).map(\.title) == ["First"])
        #expect(library.albums(inFolder: "/Volumes/QA/Music/Gone", source: id).isEmpty)
        #expect(library.albums(inFolder: "/Volumes/QA/Music", source: id).count == 3)
    }

    @Test("A tag edit that renames an album keeps its folder's page listing it")
    func tagEditFollows() async throws {
        let (library, root, id) = try library()
        defer { removeScratch(root) }
        let rock = "/Volumes/QA/Music/Rock"
        #expect(await until { library.albums(inFolder: rock, source: id).map(\.title) == ["First"] })
        // Only `album` changes; the album key the tree holds is a column SQLite works out from it.
        try await library.database.writer.write { db in try db.execute(sql: "UPDATE track SET album = 'First Light' WHERE album = 'First'") }
        #expect(await until { library.albums(inFolder: rock, source: id).map(\.title) == ["First Light"] })
    }

    @Test("A folder whose songs are all missing leaves the tree")
    func missingSongsLeave() async throws {
        let (library, root, id) = try library()
        defer { removeScratch(root) }
        let rock = "/Volumes/QA/Music/Rock"
        #expect(await until { library.folderTrees[id]?.node(at: rock) != nil })
        try await library.database.writer.write { db in try db.execute(sql: "UPDATE track SET isMissing = 1 WHERE filePath LIKE '%/Rock/%'") }
        #expect(await until { library.folderTrees[id] != nil && library.folderTrees[id]?.node(at: rock) == nil })
        #expect(library.folderTrees[id]?.children(of: "/Volumes/QA/Music").map(\.name) == ["Jazz"])
    }

    @Test("With the local library off there are no folders to list")
    func localLibraryOff() async throws {
        let (library, root, id) = try library()
        defer { removeScratch(root) }
        #expect(await until { library.folderTrees[id] != nil })
        library.setFilesOn(false)
        #expect(await until { library.folderTrees.isEmpty })
        library.setFilesOn(true)
        #expect(await until { library.folderTrees[id]?.root.tracks == 5 })
    }

    @Test("A folder's page fixes its source, keeps its filter only while the app is open, and names its source for removal")
    func scope() {
        let item = SidebarItem.folder(7, "/Volumes/QA/Music/Jazz")
        #expect(FilterScope.sidebar(item).fixedFacets == [.source])
        #expect(FilterScope.sidebar(item).storageKey == nil)
        #expect(!FilterScope.sidebar(item).listsSongs)
        #expect(item.sourceID == 7)
        #expect(SidebarItem.source(7).sourceID == 7)
        #expect(SidebarItem.albums.sourceID == nil)
    }
}
