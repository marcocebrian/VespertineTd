//
// Vespertine: what the Analysis tab may offer for a song. Analysis reads a file; a song a service streams has none (TIDAL, a music
// server), so the tab offers no button for it, only the reason. A control that does nothing isn't shown.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineLibrary

@Suite("Analysis offer")
struct AnalysisOfferTests {
    @Test("A lossless file may be analyzed; a DSD file or a lossy one may not, and a streamed song has no file to read")
    func offer() throws {
        let (database, _) = try TestLibrary.files()
        try database.addStreamedSource(provider: "tidal", account: "me", name: "TIDAL")
        try database.writeStreamedSongs([TestLibrary.song("1", title: "Streamed FLAC", artist: "A", album: "B", number: 1),
                                         TestLibrary.song("2", title: "Streamed AAC", artist: "A", album: "B", number: 2, suffix: "m4a", bits: nil, rate: 44_100)],
                                        provider: "tidal", account: "me")
        let tracks = try database.allTracks()
        let file = try #require(tracks.first { !$0.isStreamed })
        #expect(file.isLossless && file.analysisOffer == .file)
        var dsd = file
        dsd.isDSD = true
        #expect(dsd.analysisOffer == .dsd)
        var lossy = file
        lossy.isLossless = false
        #expect(lossy.analysisOffer == .lossy)
        for streamed in tracks.filter(\.isStreamed) {
            #expect(streamed.analysisOffer == .streamed, "\(streamed.title)")
            #expect(!streamed.analysisOffer.hasButton)
        }
        #expect(file.analysisOffer.hasButton && !AnalysisOffer.dsd.hasButton && !AnalysisOffer.lossy.hasButton)
    }

    @Test("Every offer has a sentence for the tab, and a streamed song's names why there is no button")
    func sentences() {
        for offer in [AnalysisOffer.dsd, .lossy, .streamed] { #expect(!offer.explanation.isEmpty) }
        #expect(AnalysisOffer.file.explanation.isEmpty)
        #expect(AnalysisOffer.streamed.explanation == "Analysis reads a file, and a song streamed from a service has none here.")
    }
}
