//
// Vespertine: a source's folders, as the sidebar shows them.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

private func entry(_ directory: String, _ album: String = "album", tracks: Int = 1) -> FolderTree.Entry {
    FolderTree.Entry(directory: directory, albumKey: album, tracks: tracks)
}

private func names(_ tree: FolderTree, _ path: String) -> [String] {
    tree.children(of: path).map(\.name)
}

@Suite("Folder tree")
struct FolderTreeTests {
    @Test("Folders nest under the source the way they do on disk")
    func nesting() throws {
        let tree = FolderTree(root: "/Music", entries: [
            entry("/Music/Jazz/The Vesper Quartet/Night Moves", "night"),
            entry("/Music/Jazz/The Vesper Quartet/Downstairs", "down"),
            entry("/Music/Rock/Static Lines/First", "first"),
        ])
        #expect(tree.root.path == "/Music")
        #expect(names(tree, "/Music") == ["Jazz", "Rock"])
        #expect(names(tree, "/Music/Jazz") == ["The Vesper Quartet"])
        #expect(names(tree, "/Music/Jazz/The Vesper Quartet") == ["Downstairs", "Night Moves"])
        let album = try #require(tree.node(at: "/Music/Jazz/The Vesper Quartet/Night Moves"))
        #expect(album.name == "Night Moves")
        #expect(album.depth == 3)
        #expect(album.children.isEmpty)
        #expect(tree.parent(of: album.path) == "/Music/Jazz/The Vesper Quartet")
        #expect(tree.ancestors(of: album.path) == ["/Music", "/Music/Jazz", "/Music/Jazz/The Vesper Quartet"])
        #expect(tree.count == 8)
    }

    @Test("A folder with only folders in it is still listed, and counts the songs below it")
    func foldersWithoutSongsOfTheirOwn() throws {
        let tree = FolderTree(root: "/Music", entries: [
            entry("/Music/Artist/Album One", "one", tracks: 10),
            entry("/Music/Artist/Album Two", "two", tracks: 8),
            entry("/Music/Artist", "loose", tracks: 1),
            entry("/Music", "single", tracks: 2),
        ])
        let artist = try #require(tree.node(at: "/Music/Artist"))
        #expect(artist.albumKeys == ["loose"])
        #expect(artist.tracks == 19)
        #expect(tree.root.tracks == 21)
        #expect(tree.root.albumKeys == ["single"])
        #expect(tree.albumKeys(under: "/Music/Artist") == ["one", "two", "loose"])
        #expect(tree.albumKeys(under: "/Music") == ["one", "two", "loose", "single"])
        #expect(tree.albumKeys(under: "/Music/Artist/Album Two") == ["two"])
    }

    @Test("Folders in between that hold nothing but one folder are kept")
    func emptyIntermediateFolders() throws {
        let tree = FolderTree(root: "/Volumes/Music Share", entries: [entry("/Volumes/Music Share/a/b/c/d/Album", "x", tracks: 3)])
        #expect(names(tree, "/Volumes/Music Share") == ["a"])
        #expect(names(tree, "/Volumes/Music Share/a/b/c") == ["d"])
        for path in ["/Volumes/Music Share/a", "/Volumes/Music Share/a/b/c/d"] {
            let node = try #require(tree.node(at: path))
            #expect(node.albumKeys.isEmpty)
            #expect(node.tracks == 3)
        }
    }

    @Test("A source without songs is a root with no folders")
    func emptySource() {
        let tree = FolderTree(root: "/Music", entries: [])
        #expect(tree.root.children.isEmpty)
        #expect(tree.root.tracks == 0)
        #expect(tree.count == 1)
        #expect(tree.albumKeys(under: "/Music").isEmpty)
        #expect(tree.node(at: "/Music/Nothing") == nil)
        #expect(tree.albumKeys(under: "/Music/Nothing").isEmpty)
    }

    @Test("Folders sort as the Finder sorts them: numbers by value, case and accents beside the plain letter")
    func sorting() throws {
        let tree = FolderTree(root: "/M", entries: ["Disc 10", "disc 2", "Disc 1", "Zappa", "Édith", "abba", "ABBA", "Beyoncé", "beyonce live", "10cc", "2Pac"]
            .map { entry("/M/\($0)") })
        let sorted = names(tree, "/M")
        #expect(sorted.prefix(2) == ["2Pac", "10cc"])
        #expect(Array(sorted.drop { !$0.hasPrefix("Disc") && !$0.hasPrefix("disc") }.prefix(3)) == ["Disc 1", "disc 2", "Disc 10"])
        #expect(sorted.last == "Zappa")
        // "Édith" sits with the E's, not after Zappa; the two spellings of ABBA sit together in a fixed order.
        #expect(try #require(sorted.firstIndex(of: "Édith")) < #require(sorted.firstIndex(of: "Zappa")))
        let abba = try #require(sorted.firstIndex(of: "ABBA")), lower = try #require(sorted.firstIndex(of: "abba"))
        #expect(abs(abba - lower) == 1)
        let again = FolderTree(root: "/M", entries: ["Zappa", "abba", "ABBA", "Édith"].reversed().map { entry("/M/\($0)") })
        #expect(names(again, "/M").filter { $0.lowercased() == "abba" } == sorted.filter { $0.lowercased() == "abba" })
    }

    @Test("Names with odd characters are folders like any other")
    func oddCharacters() throws {
        let odd = ["100%", "AC_DC", "Sigur Rós", "東京事変", "🎷 Sax", " leading space", "trailing space ", ".hidden", "a\\b", "colon: yes",
                   "quote \"x\"", "new\nline", "R&B; Soul", "it's", "[2001] Live", "*", "~", "..dots"]
        let tree = FolderTree(root: "/Music", entries: odd.map { entry("/Music/\($0)/CD 1", $0) })
        #expect(Set(names(tree, "/Music")) == Set(odd))
        for name in odd {
            let node = try #require(tree.node(at: "/Music/\(name)"))
            #expect(node.name == name)
            #expect(tree.albumKeys(under: node.path) == [name])
            #expect(names(tree, node.path) == ["CD 1"])
        }
    }

    @Test("Two spellings of the same accented name are one folder, as on APFS")
    func unicodeNormalization() {
        let composed = "Caf\u{E9}", decomposed = "Cafe\u{301}"
        let tree = FolderTree(root: "/M", entries: [entry("/M/\(composed)", "a"), entry("/M/\(decomposed)", "b")])
        #expect(tree.children(of: "/M").count == 1)
        #expect(tree.albumKeys(under: "/M/\(composed)") == ["a", "b"])
    }

    @Test("Songs outside the source's folder are left out, and a folder that only starts with its name is not inside it")
    func outsideTheRoot() {
        let tree = FolderTree(root: "/Music", entries: [
            entry("/Music/In", "in"),
            entry("/Music Extra/Out", "out"),
            entry("/Other/Place", "other"),
            entry("/Musi", "short"),
        ])
        #expect(names(tree, "/Music") == ["In"])
        #expect(tree.albumKeys(under: "/Music") == ["in"])
    }

    @Test("A trailing slash on the source or a folder changes nothing, and a source at the top of a disk works")
    func slashes() {
        let tree = FolderTree(root: "/Music/", entries: [entry("/Music/A/", "a"), entry("/Music/A", "b")])
        #expect(tree.root.path == "/Music")
        #expect(names(tree, "/Music") == ["A"])
        #expect(tree.albumKeys(under: "/Music/A/") == ["a", "b"])
        let top = FolderTree(root: "/", entries: [entry("/Volumes/Disk/Album", "x"), entry("/", "root")])
        #expect(names(top, "/") == ["Volumes"])
        #expect(top.ancestors(of: "/Volumes/Disk/Album") == ["/", "/Volumes", "/Volumes/Disk"])
        #expect(top.albumKeys(under: "/") == ["x", "root"])
    }

    @Test("The same folder and album listed twice add up instead of repeating")
    func duplicates() throws {
        let tree = FolderTree(root: "/M", entries: [entry("/M/A", "x", tracks: 2), entry("/M/A", "x", tracks: 3), entry("/M/A", "y", tracks: 1)])
        let a = try #require(tree.node(at: "/M/A"))
        #expect(a.albumKeys == ["x", "y"])
        #expect(a.tracks == 6)
    }

    @Test("A very deep tree is built and walked without recursion running out", .timeLimit(.minutes(1)))
    func veryDeep() throws {
        // Paths on macOS stop at 1024 bytes: 500 one-letter folders is past anything a disk can hold.
        let depth = 500
        let deepest = "/M/" + Array(repeating: "d", count: depth).joined(separator: "/")
        let tree = FolderTree(root: "/M", entries: [entry(deepest, "deep", tracks: 4)])
        #expect(tree.count == depth + 1)
        let node = try #require(tree.node(at: deepest))
        #expect(node.depth == depth)
        #expect(tree.ancestors(of: deepest).count == depth)
        #expect(tree.albumKeys(under: "/M") == ["deep"])
        #expect(tree.root.tracks == 4)
        #expect(tree == FolderTree(root: "/M", entries: [entry(deepest, "deep", tracks: 4)]))
    }

    @Test("A big library's folders (60,000 albums) build into the right tree", .timeLimit(.minutes(1)))
    func large() throws {
        // 600 genres or letters, 20 artists each, 5 albums each, 2 discs on every fifth album.
        var entries: [FolderTree.Entry] = []
        for g in 0..<600 {
            for a in 0..<20 {
                for b in 0..<5 {
                    let album = "/Library/Genre \(g)/Artist \(a)/Album \(b)"
                    if b == 0 {
                        entries.append(entry(album + "/Disc 1", "\(g)-\(a)-\(b)", tracks: 6))
                        entries.append(entry(album + "/Disc 2", "\(g)-\(a)-\(b)", tracks: 6))
                    } else {
                        entries.append(entry(album, "\(g)-\(a)-\(b)", tracks: 10))
                    }
                }
            }
        }
        let tree = FolderTree(root: "/Library", entries: entries.shuffled())
        #expect(tree.root.children.count == 600)
        #expect(tree.count == 1 + 600 + 600 * 20 + 600 * 20 * 5 + 600 * 20 * 2)
        #expect(tree.root.tracks == 600 * 20 * (4 * 10 + 12))
        #expect(names(tree, "/Library").prefix(3) == ["Genre 0", "Genre 1", "Genre 2"])
        #expect(names(tree, "/Library").last == "Genre 599")
        #expect(names(tree, "/Library/Genre 7/Artist 3/Album 0") == ["Disc 1", "Disc 2"])
        #expect(tree.albumKeys(under: "/Library/Genre 7").count == 100)
        #expect(tree.albumKeys(under: "/Library").count == 60_000)
    }
}

@Suite("Folder tree from the library")
struct FolderTreeLibraryTests {
    private func track(_ path: String, album: String, source: Int64, missing: Bool = false) -> Track {
        var t = Track.transient(location: path, title: (path as NSString).lastPathComponent, album: album)
        t.sourceId = source
        t.filePath = path
        t.isMissing = missing
        return t
    }

    @Test("The library lists each source's folders with their albums and song counts, leaving missing songs out")
    func entriesFromTheLibrary() throws {
        let db = try LibraryDatabase.inMemory()
        let music = try db.addSource(LibrarySource(path: "/Music", mode: .reference))
        let share = try db.addSource(LibrarySource(path: "/Volumes/Music Share", mode: .reference, remoteURL: "smb://nas.local/Music%20Share"))
        let m = try #require(music.id), s = try #require(share.id)
        try db.writer.write { db in
            for t in [track("/Music/Jazz/Night/01.flac", album: "Night", source: m),
                      track("/Music/Jazz/Night/02.flac", album: "Night", source: m),
                      track("/Music/Jazz/Night/03.flac", album: "Night", source: m, missing: true),
                      track("/Music/Loose.flac", album: "Loose", source: m),
                      track("/Volumes/Music Share/100%/a, b.flac", album: "Odd, name", source: s)] {
                var t = t
                try t.insert(db)
            }
        }
        let entries = try db.writer.read { d in try db.folderEntries(d) }
        let trees = FolderTree.trees(roots: [m: "/Music", s: "/Volumes/Music Share"], entries: entries)
        let jazz = try #require(trees[m]?.node(at: "/Music/Jazz/Night"))
        #expect(jazz.tracks == 2)
        #expect(jazz.albumKeys.count == 1)
        #expect(trees[m]?.root.tracks == 3)
        #expect(trees[m]?.root.albumKeys.count == 1)
        #expect(trees[s]?.children(of: "/Volumes/Music Share").map(\.name) == ["100%"])
        #expect(trees[s]?.root.tracks == 1)
    }
}
