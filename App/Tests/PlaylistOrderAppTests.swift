// Vespertine: tests that playlists can be arranged by hand in the sidebar, and that the order is kept.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Arranging playlists in the sidebar") @MainActor
struct PlaylistOrderAppTests {
    private func store(_ root: URL) throws -> LibraryStore {
        try LibraryStore(dataDirectory: root.appendingPathComponent("database"))
    }

    private func names(_ library: LibraryStore) throws -> [String] { try library.database.playlists().map(\.name) }

    @Test("Drag and Move Up / Move Down change the order, which is the same after the library is opened again")
    func arranging() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-playlist-order-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeScratch(root) }
        var library: LibraryStore? = try store(root)
        for name in ["Road Trip", "Morning", "Jazz"] { _ = try #require(library?.createPlaylist(name: name)) }
        let mine = try #require(library).database
        func shown() throws -> [Playlist] { try mine.playlists().filter { !$0.isSmart } }

        // Dragging "Jazz" to the top of the list.
        let all = try mine.playlists()
        try #require(library).movePlaylists(all, from: [all.count - 1], to: 0)
        #expect(try names(#require(library)) == ["Jazz", Playlist.hiResName, Playlist.suspectName, "Road Trip", "Morning"])

        // Move Down on "Jazz", then Move Up on "Morning".
        let first = try mine.playlists()
        #expect(try #require(library).canMovePlaylist(first[0], by: -1, among: first) == false)
        try #require(library).movePlaylist(first[0], by: 1, among: first)
        let second = try mine.playlists()
        try #require(library).movePlaylist(second[4], by: -1, among: second)
        #expect(try names(#require(library)) == [Playlist.hiResName, "Jazz", Playlist.suspectName, "Morning", "Road Trip"])
        #expect(try shown().map(\.name) == ["Jazz", "Morning", "Road Trip"])

        // A new playlist goes to the end; the arrangement is still there when the library is opened again.
        _ = try #require(library).createPlaylist(name: "New One")
        library = nil
        let reopened = try store(root)
        #expect(try names(reopened) == [Playlist.hiResName, "Jazz", Playlist.suspectName, "Morning", "Road Trip", "New One"])
    }
}
