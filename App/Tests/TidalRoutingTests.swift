// Vespertine (this fork): where a TIDAL playlist's edits go, and the removes and moves that carry a change to TIDAL. Off, the
// sync routes nothing and queues nothing.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import VespertineLibrary
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL routing") @MainActor
struct TidalRoutingTests {
    @Test("A playlist goes to TIDAL only when it stands for one of TIDAL's (or is being created there) and TIDAL is on")
    func playlistTarget() {
        #expect(TidalRouting.target(linked: true, tidalOn: true) == .tidal)
        #expect(TidalRouting.target(linked: false, tidalOn: true) == .local)
        #expect(TidalRouting.target(linked: true, tidalOn: false) == .local)
    }

    @Test("Songs added to a TIDAL playlist: TIDAL songs by id; local songs need their TIDAL version found by ISRC")
    func adds() {
        let plan = TidalRouting.additions([(10, "70"), (11, nil), (12, "72")])
        #expect(plan.tidal == ["70", "72"] && plan.needsLookup == [11])
    }

    @Test("A removal from a TIDAL playlist becomes removes by song and place (highest place first)")
    func removals() {
        #expect(TidalRouting.edits(from: ["1", "2", "3", "2"], to: ["1", "3"]) == [.remove(trackId: "2", index: 3), .remove(trackId: "2", index: 1)])
    }

    @Test("A reorder becomes moves that turn the old order into the new", arguments: [
        (["1", "2", "3", "4"], ["3", "1", "2", "4"]),
        (["5", "6", "7", "8"], ["8", "7", "6", "5"]),
        (["1", "2", "3", "2", "4"], ["4", "2", "1"]),
        (["1", "2"], []),
    ])
    func moves(old: [String], new: [String]) {
        #expect(TidalRouting.apply(TidalRouting.edits(from: old, to: new), to: old) == new)
    }

    @Test("One move for one song moved up")
    func oneMove() {
        #expect(TidalRouting.edits(from: ["1", "2", "3", "4"], to: ["3", "1", "2", "4"]) == [.move(from: 2, to: 0)])
    }

    @Test("Writes made offline wait in the library across launches, and the count says so")
    func pendingSurvives() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-tidal-sync-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("library.sqlite")
        do {
            let sync = TidalSyncModel(database: try LibraryDatabase(url: file))
            #expect(sync.pending == 0)
            #expect(!sync.isTidalPlaylist(1), "no app model, TIDAL off: nothing is routed")
            sync.enqueue([.favorite(kind: .track, id: "99900001", on: true), .createPlaylist(localId: 7, title: "Road", description: "")])
            #expect(sync.pending == 2)
            #expect(sync.pendingCreates == [7])
        }
        let again = TidalSyncModel(database: try LibraryDatabase(url: file))
        #expect(again.pending == 2)
        #expect(TidalSyncQueue.pending(in: try LibraryDatabase(url: file)).first == .favorite(kind: .track, id: "99900001", on: true))
    }
}
