//
// Vespertine (this fork): where a playlist edit goes: to TIDAL for a TIDAL playlist (while TIDAL is on), to the library alone
// otherwise. Pure, so the rules are tested apart from the views.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineTidal

enum TidalRouting {
    /// TIDAL's provider id, for files that don't import VespertineTidal.
    static let provider = Tidal.providerID

    enum Target: Equatable { case local, tidal }

    /// A playlist's edits go to TIDAL when it stands for one of TIDAL's (or is being created there) and TIDAL is on.
    static func target(linked: Bool, tidalOn: Bool) -> Target { linked && tidalOn ? .tidal : .local }

    /// Songs added to a TIDAL playlist (library id, TIDAL id when it is a TIDAL song or has a TIDAL copy): TIDAL's go by id; a
    /// local song has to be found on TIDAL by its ISRC first.
    static func additions(_ tracks: [(Int64, String?)]) -> (tidal: [String], needsLookup: [Int64]) {
        (tracks.compactMap(\.1), tracks.filter { $0.1 == nil }.map(\.0))
    }

    enum Edit: Equatable {
        case remove(trackId: String, index: Int)
        case move(from: Int, to: Int)
    }

    /// The removes, then moves, that turn a TIDAL playlist's items (`old`, TIDAL ids) into `new`. Removes go from the highest
    /// place down, so each place is still right when it is sent.
    static func edits(from old: [String], to new: [String]) -> [Edit] {
        // What stays: each id of `new`, matched to its occurrences in `old` in order; the rest of `old` is removed.
        var wanted = Dictionary(new.map { ($0, 1) }, uniquingKeysWith: +)
        var kept: [String] = []
        var removed: [Edit] = []
        for (index, id) in old.enumerated() {
            if let n = wanted[id], n > 0 { wanted[id] = n - 1; kept.append(id) } else { removed.append(.remove(trackId: id, index: index)) }
        }
        var edits = Array(removed.reversed())
        // Moves: put each place's song there, taking it from further down.
        var current = kept
        for target in new.indices where target < current.count {
            guard current[target] != new[target], let from = current[(target + 1)...].firstIndex(of: new[target]) else { continue }
            let song = current.remove(at: from)
            current.insert(song, at: target)
            edits.append(.move(from: from, to: target))
        }
        return edits
    }

    /// `edits` applied to `list` (what TIDAL does with them), for tests.
    static func apply(_ edits: [Edit], to list: [String]) -> [String] {
        var list = list
        for edit in edits {
            switch edit {
            case .remove(_, let index): list.remove(at: index)
            case .move(let from, let to): let song = list.remove(at: from); list.insert(song, at: to)
            }
        }
        return list
    }
}

/// What the library asks of TIDAL for a TIDAL playlist's edits (the app's TIDAL sync, while TIDAL is on).
@MainActor
protocol TidalPlaylistRouter: AnyObject {
    func isTidalPlaylist(_ id: Int64) -> Bool
    /// Songs dropped or added: TIDAL songs go in, local songs by their TIDAL version (ISRC), or are refused.
    func append(_ trackIDs: [Int64], to playlist: Int64)
    /// The playlist's TIDAL songs before and after a removal or a reorder (already written to the library).
    func reordered(_ playlist: Int64, from old: [String], to new: [String])
    func renamed(_ playlist: Int64, to name: String)
    func deleted(uuid: String)
}
