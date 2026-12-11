//
// Vespertine (this fork): the inspector's TIDAL group names the quality TIDAL lists in words, each once.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Testing
@testable import Vespertine

@Suite("TIDAL details")
@MainActor
struct TidalDetailsTests {
    @Test("TIDAL's quality and media tags in words, each once")
    func listedQuality() {
        #expect(TidalDetailsSection.listed("HI_RES_LOSSLESS", tags: ["HIRES_LOSSLESS", "LOSSLESS", "DOLBY_ATMOS"])
                == "Hi-Res Lossless · Lossless · Dolby Atmos")
        #expect(TidalDetailsSection.listed("LOSSLESS", tags: []) == "Lossless")
        #expect(TidalDetailsSection.listed("SOMETHING_NEW", tags: ["SOMETHING_NEW"]) == "SOMETHING_NEW")
    }
}
