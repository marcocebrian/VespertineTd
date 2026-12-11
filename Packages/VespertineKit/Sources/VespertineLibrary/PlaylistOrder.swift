//
// Vespertine: arranging playlists by hand: the move rules, and keeping the order.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB

/// How playlists are moved about in the sidebar. These are the rules alone, on lists of playlist ids; the library keeps
/// the result (see `LibraryDatabase.setPlaylistOrder`).
public enum PlaylistOrder {
    /// `ids` with the ones at `offsets` moved to stand before the one now at `destination` (`destination == ids.count` is the
    /// end): the meaning of SwiftUI's `onMove`.
    public static func moving(_ ids: [Int64], from offsets: IndexSet, to destination: Int) -> [Int64] {
        let valid = offsets.filter { ids.indices.contains($0) }
        let moved = valid.map { ids[$0] }
        let before = valid.filter { $0 < destination }.count
        var rest = ids
        for index in valid.reversed() { rest.remove(at: index) }
        rest.insert(contentsOf: moved, at: max(0, min(rest.count, destination - before)))
        return rest
    }

    /// `ids` with `id` one place up (`step` -1) or down (`step` 1); unchanged where it is already at that end, or isn't there.
    public static func moving(_ id: Int64, by step: Int, in ids: [Int64]) -> [Int64] {
        guard canMove(id, by: step, in: ids), let index = ids.firstIndex(of: id) else { return ids }
        var result = ids
        result.swapAt(index, index + step)
        return result
    }

    public static func canMove(_ id: Int64, by step: Int, in ids: [Int64]) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        return ids.indices.contains(index + step)
    }

    /// The whole list `all` once the ones in `shown` have been arranged: those that are shown take, in their new order, the
    /// places the shown ones had; the others (a playlist the sidebar keeps elsewhere) stay where they were.
    public static func applying(_ shown: [Int64], to all: [Int64]) -> [Int64] {
        let present = Set(all)
        var seen = Set<Int64>()
        let wanted = shown.filter { present.contains($0) && seen.insert($0).inserted }
        // A shown playlist that was left out of `shown` keeps its own place.
        let moving = Set(wanted)
        var next = wanted.makeIterator()
        return all.map { moving.contains($0) ? (next.next() ?? $0) : $0 }
    }
}

public extension LibraryDatabase {
    /// Keeps `ids` as the order of those playlists (the first is listed first). They may be only the playlists the sidebar shows:
    /// the others (a playlist of a server that is switched off, say) stay in the places they had among them. Every playlist is
    /// numbered again, 0 up, so a library whose numbers tie (made before playlists had an order) is made clear.
    func setPlaylistOrder(_ ids: [Int64]) throws {
        try writer.write { db in
            let current = try Int64.fetchAll(db, sql: "SELECT id FROM playlist ORDER BY sortIndex, name")
            for (index, id) in PlaylistOrder.applying(ids, to: current).enumerated() {
                try db.execute(sql: "UPDATE playlist SET sortIndex = ? WHERE id = ? AND sortIndex != ?", arguments: [index, id, index])
            }
        }
    }
}
