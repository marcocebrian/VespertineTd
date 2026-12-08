//
// Vespertine: a song the Mac streams (from a music server or TIDAL) has no file to send to a phone. The Mac says where it
// streams from, so the phone can mark it "Plays on the Mac" and leave it to the Mac; an older Mac or phone is unaffected.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
@testable import VespertineRemoteProtocol

@Suite("A song that plays on the Mac only")
struct MacOnlySongTests {
    private func song(macOnly: String?) -> TrackSummary {
        TrackSummary(id: 7, title: "Lantern Theme", artist: "The Vesper Quartet", album: "Obsidian Hours", albumKey: "obsidian", duration: 40,
                     trackNumber: 1, discNumber: 1, format: "FLAC · 24-bit ≈", artworkKey: nil, favorite: false, macOnly: macOnly)
    }

    @Test("Where it streams from goes to the phone and back unchanged")
    func roundTrip() throws {
        let sent = song(macOnly: "TIDAL")
        let read = try JSONDecoder().decode(TrackSummary.self, from: JSONEncoder().encode(sent))
        #expect(read.macOnly == "TIDAL" && read == sent)
    }

    @Test("A file, and a song from an older Mac that never says, is not marked")
    func olderMac() throws {
        var older = try JSONSerialization.jsonObject(with: JSONEncoder().encode(song(macOnly: "TIDAL"))) as! [String: Any]
        older["macOnly"] = nil
        let read = try JSONDecoder().decode(TrackSummary.self, from: JSONSerialization.data(withJSONObject: older))
        #expect(read.macOnly == nil)
        #expect(try JSONDecoder().decode(TrackSummary.self, from: JSONEncoder().encode(song(macOnly: nil))).macOnly == nil)
    }

    @Test("The song's version in the other layout keeps the mark")
    func otherLayoutKeepsIt() {
        var stereo = song(macOnly: "Home Server")
        stereo.surround = false
        stereo.otherLayout = TrackVersion(id: 8, album: "Obsidian Hours (Atmos)", albumKey: "obsidian-atmos", duration: 40, format: "E-AC-3", artworkKey: nil)
        #expect(stereo.asOtherLayout?.macOnly == "Home Server")
    }
}
