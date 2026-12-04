//
// Vespertine: a source's folders, as the sidebar shows them.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB

/// The folders of one source that hold music, nested as on disk, with the albums each one holds.
///
/// Built from the library rather than from the disk, so a share that is offline or a drive that is unplugged still shows
/// its folders, and a folder with no music anywhere below it is not listed. A folder that holds only folders (an
/// artist's folder of albums) is listed, with the songs below it counted.
///
/// The nodes are kept in one flat array (a parent always before its children) and walked with loops, never recursion:
/// a big library has tens of thousands of folders, and a deep one hundreds of levels, which recursion on a background
/// thread's small stack would not survive.
public struct FolderTree: Sendable {
    /// Songs of one album in one folder: a row of `LibraryDatabase.folderEntries`.
    public struct Entry: Sendable, Hashable {
        public var directory: String
        public var albumKey: String
        public var tracks: Int

        public init(directory: String, albumKey: String, tracks: Int) {
            self.directory = directory
            self.albumKey = albumKey
            self.tracks = tracks
        }
    }

    public struct Node: Sendable, Hashable, Identifiable {
        public var id: String { path }
        /// The folder's full path, without a trailing slash (the source's own is its root).
        public let path: String
        public let name: String
        /// 0 for the source's folder itself.
        public let depth: Int
        let parent: Int?
        /// Indexes into `nodes`, in the Finder's order.
        public internal(set) var children: [Int] = []
        /// Songs in this folder and every folder below it.
        public internal(set) var tracks = 0
        /// The albums with songs directly in this folder (not below it), sorted.
        public internal(set) var albumKeys: [String] = []
    }

    /// Every folder; `nodes[0]` is the source's own.
    public private(set) var nodes: [Node]
    private var indexes: [String: Int]

    public init(root: String, entries: some Sequence<Entry>) {
        let root = Self.trimmed(root)
        nodes = [Node(path: root, name: Self.lastComponent(of: root), depth: 0, parent: nil)]
        indexes = [root: 0]
        let inside = root == "/" ? "/" : root + "/"
        var albums: [Int: Set<String>] = [:]
        var own: [Int: Int] = [:]
        for entry in entries {
            let directory = Self.trimmed(entry.directory)
            guard directory == root || directory.hasPrefix(inside) else { continue }
            let index = insert(directory)
            albums[index, default: []].insert(entry.albumKey)
            own[index, default: 0] += entry.tracks
        }
        for (index, keys) in albums { nodes[index].albumKeys = keys.sorted() }
        // Children come after their parents, so going backwards adds each folder's total into its parent's after its own
        // children have added theirs.
        for (index, count) in own { nodes[index].tracks = count }
        for index in nodes.indices.reversed() {
            if let parent = nodes[index].parent { nodes[parent].tracks += nodes[index].tracks }
        }
        let names = nodes.map(\.name)
        for index in nodes.indices where nodes[index].children.count > 1 {
            nodes[index].children.sort { Self.precedes(names[$0], names[$1]) }
        }
    }

    /// The node for `path`, adding it and any folder between it and the nearest folder already known.
    private mutating func insert(_ path: String) -> Int {
        if let known = indexes[path] { return known }
        var missing = [path]
        var parent = Self.parentPath(of: path)
        var parentIndex: Int
        while true {
            if let known = indexes[parent] { parentIndex = known; break }
            missing.append(parent)
            parent = Self.parentPath(of: parent)
        }
        for folder in missing.reversed() {
            let node = Node(path: folder, name: Self.lastComponent(of: folder), depth: nodes[parentIndex].depth + 1, parent: parentIndex)
            nodes.append(node)
            let index = nodes.count - 1
            nodes[parentIndex].children.append(index)
            indexes[folder] = index
            parentIndex = index
        }
        return parentIndex
    }

    public var root: Node { nodes[0] }
    /// Folders, the source's own included.
    public var count: Int { nodes.count }

    public func node(at path: String) -> Node? { indexes[Self.trimmed(path)].map { nodes[$0] } }

    /// The folders directly inside `path`, in the Finder's order.
    public func children(of path: String) -> [Node] {
        guard let index = indexes[Self.trimmed(path)] else { return [] }
        return nodes[index].children.map { nodes[$0] }
    }

    public func parent(of path: String) -> String? {
        indexes[Self.trimmed(path)].flatMap { nodes[$0].parent }.map { nodes[$0].path }
    }

    /// The folders that hold `path`, from the source's own down to its parent (to open in the sidebar to show it).
    public func ancestors(of path: String) -> [String] {
        guard var index = indexes[Self.trimmed(path)] else { return [] }
        var paths: [String] = []
        while let parent = nodes[index].parent {
            paths.append(nodes[parent].path)
            index = parent
        }
        return paths.reversed()
    }

    /// The albums with songs in `path` or any folder below it.
    public func albumKeys(under path: String) -> Set<String> {
        guard let start = indexes[Self.trimmed(path)] else { return [] }
        var keys = Set<String>()
        var stack = [start]
        while let index = stack.popLast() {
            keys.formUnion(nodes[index].albumKeys)
            stack.append(contentsOf: nodes[index].children)
        }
        return keys
    }

    /// One tree per source, for the sources in `roots` (source id to its folder's canonical path).
    public static func trees(roots: [Int64: String], entries: [Int64: [Entry]]) -> [Int64: FolderTree] {
        var trees: [Int64: FolderTree] = [:]
        for (id, root) in roots { trees[id] = FolderTree(root: root, entries: entries[id] ?? []) }
        return trees
    }

    // MARK: Paths and names

    private static func trimmed(_ path: String) -> String {
        guard path.utf8.count > 1, path.utf8.last == UInt8(ascii: "/") else { return path }
        var path = path
        while path.utf8.count > 1, path.utf8.last == UInt8(ascii: "/") { path.removeLast() }
        return path
    }

    private static func parentPath(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    private static func lastComponent(of path: String) -> String {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    /// The Finder's order ("Disc 2" before "Disc 10", case and accents beside the plain letter); names it can't tell
    /// apart ("ABBA", "abba") keep one fixed order.
    static func precedes(_ a: String, _ b: String) -> Bool {
        switch a.localizedStandardCompare(b) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: Array(a.unicodeScalars.lazy.map(\.value)).lexicographicallyPrecedes(b.unicodeScalars.lazy.map(\.value))
        }
    }
}

extension FolderTree: Equatable {
    // The index follows from the nodes.
    public static func == (a: FolderTree, b: FolderTree) -> Bool { a.nodes == b.nodes }
}

extension LibraryDatabase {
    /// Every folder that holds songs, with the albums in it and how many of their songs, by source: what `FolderTree`
    /// is built from. One row per folder and album, so a big library hands over thousands of rows, not every song.
    public func folderEntries(_ db: Database) throws -> [Int64: [FolderTree.Entry]] {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT sourceId, vesperFolder(filePath) AS folder, albumKey, count(*) AS tracks FROM track
            WHERE isMissing = 0 AND filePath != '' AND sourceId IS NOT NULL AND \(try visibleTracksClause(db))
            GROUP BY sourceId, folder, albumKey
            """)
        var entries: [Int64: [FolderTree.Entry]] = [:]
        while let row = try rows.next() {
            entries[row["sourceId"], default: []].append(FolderTree.Entry(directory: row["folder"], albumKey: row["albumKey"], tracks: row["tracks"]))
        }
        return entries
    }

    /// `vesperFolder(path)`: the folder a file is in ("/Music/A/01.flac" → "/Music/A").
    static func folderOf(_ path: String) -> String {
        let utf8 = path.utf8
        guard let slash = utf8.lastIndex(of: UInt8(ascii: "/")) else { return "" }
        return slash == utf8.startIndex ? "/" : String(path[..<slash])
    }
}
