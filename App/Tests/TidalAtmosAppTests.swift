//
// Vespertine: TIDAL (unofficial, beta). Honest marks. A TIDAL badge never promises more than this listener will get: not above
// the quality they chose, nor above what their sign-in allows. An album that is only a Dolby Atmos mix has no tier badge (TIDAL's
// tier there describes the lossy mix, not the stereo version that may play), and an Atmos album says when it plays in stereo
// here. The Dolby Atmos switch starts on and is kept. Nothing here reaches a network.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
import VespertineStreaming
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL: honest Atmos and hi-res marks") @MainActor
struct TidalAtmosAppTests {
    @Test("A tier badge is what TIDAL lists, never above the listener's quality or the sign-in's limit")
    func tierBadgeCapped() {
        #expect(TidalBadges.tier(.max, ceiling: .max, limit: nil) == .max)
        #expect(TidalBadges.tier(.max, ceiling: .lossless, limit: nil) == .lossless)
        #expect(TidalBadges.tier(.max, ceiling: .high, limit: nil) == .high)
        #expect(TidalBadges.tier(.max, ceiling: .max, limit: .lossless) == .lossless)
        #expect(TidalBadges.tier(.lossless, ceiling: .max, limit: nil) == .lossless)
        #expect(TidalBadges.tier(.max, ceiling: nil, limit: nil) == .max)
    }

    @Test("An album that is only a Dolby Atmos mix has no tier badge; one with a stereo version keeps it")
    func atmosOnlyAlbum() {
        #expect(TidalBadges.tier(.high, ceiling: .max, limit: nil, atmosOnly: true) == nil)
        let fossora = TidalCatalogueAlbum(id: "1", title: "Fossora (Dolby Atmos)", quality: .high, hasAtmos: true, atmosOnly: true)
        #expect(TidalBadges.albumLine(fossora, ceiling: .max, limit: nil, immersive: true) == ["DOLBY ATMOS"])
        let both = TidalCatalogueAlbum(id: "2", title: "Demo", quality: .max, hasAtmos: true, atmosOnly: false)
        #expect(TidalBadges.albumLine(both, ceiling: .lossless, limit: nil, immersive: true) == ["LOSSLESS", "DOLBY ATMOS"])
        let stereo = TidalCatalogueAlbum(id: "3", title: "Rumours", quality: .max)
        #expect(TidalBadges.albumLine(stereo, ceiling: .max, limit: nil, immersive: true) == ["MAX"])
    }

    @Test("With Dolby Atmos off, an Atmos album says it plays in stereo here")
    func atmosOffSaysStereo() {
        let fossora = TidalCatalogueAlbum(id: "1", title: "Fossora (Dolby Atmos)", quality: .high, hasAtmos: true, atmosOnly: true)
        #expect(TidalBadges.albumLine(fossora, ceiling: .max, limit: nil, immersive: false) == ["Dolby Atmos album, plays in stereo here"])
    }

    @Test("A song that is only an Atmos mix is marked ATMOS, or nothing with Atmos off, never TIDAL's HIGH (seen live)")
    func atmosOnlySongBadge() {
        let atmos = StreamedSong(id: "247844430", title: "Atopos", duration: 287, suffix: "m4a", mediaType: "audio/eac3")
        #expect(TidalBadges.song(atmos, ceiling: .max, limit: nil, immersive: true) == "ATMOS")
        #expect(TidalBadges.song(atmos, ceiling: .max, limit: nil, immersive: false) == nil)
        let hires = StreamedSong(id: "1", title: "Breathe", duration: 163, suffix: "flac", bitDepth: 24)
        #expect(TidalBadges.song(hires, ceiling: .max, limit: nil, immersive: true) == "MAX")
        #expect(TidalBadges.song(hires, ceiling: .lossless, limit: nil, immersive: true) == "LOSSLESS")
        #expect(TidalBadges.song(hires, ceiling: .max, limit: .lossless, immersive: true) == "LOSSLESS")
    }

    @Test("On a speaker group the Atmos mix doesn't play, so no row or album claims it (seen live: an ATMOS row played Lossless stereo)")
    func atmosOnSpeakerGroup() {
        #expect(TidalBadges.playsAtmos(immersive: true, onSpeakerGroup: false))
        #expect(!TidalBadges.playsAtmos(immersive: true, onSpeakerGroup: true))
        #expect(!TidalBadges.playsAtmos(immersive: false, onSpeakerGroup: false))
        let atmos = StreamedSong(id: "1", title: "All My Ex's Live In Texas", duration: 202, suffix: "m4a", mediaType: "audio/eac3")
        let plays = TidalBadges.playsAtmos(immersive: true, onSpeakerGroup: true)
        #expect(TidalBadges.song(atmos, ceiling: .max, limit: nil, immersive: plays) == nil)
        let album = TidalCatalogueAlbum(id: "2", title: "Ocean Front Property (Dolby Atmos)", quality: .high, hasAtmos: true, atmosOnly: true)
        #expect(TidalBadges.albumLine(album, ceiling: .max, limit: nil, immersive: plays) == ["Dolby Atmos album, plays in stereo here"])
    }

    @Test("The Dolby Atmos switch starts on, and the listener's choice is kept")
    func atmosSwitchKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "tidal-atmos-app-\(UUID().uuidString)"))
        StreamingModel.registerDefaults(defaults)
        #expect(defaults.bool(forKey: StreamingCore.immersiveKey(Tidal.providerID)))
        defaults.set(false, forKey: StreamingCore.immersiveKey(Tidal.providerID))
        #expect(!defaults.bool(forKey: StreamingCore.immersiveKey(Tidal.providerID)))
    }

    @Test("A protected Atmos stream's signal path starts with what TIDAL sent, said to be protected (seen live: the row was missing)")
    func protectedStreamRow() {
        var atmos = StreamDelivery(service: Tidal.name, quality: .max, asked: .max, codec: "E-AC-3 JOC", sampleRate: 48_000, isAtmos: true,
                                   fileExtension: "m3u8")
        atmos.protected = true
        let rendering = SystemRendering(format: "Dolby Atmos", objectLayout: nil, spatial: true, protected: true)
        let steps = SystemRenderingView(rendering: rendering, device: "Headphones", streamedFrom: atmos).steps
        #expect(steps.first?.title == "From TIDAL")
        #expect(steps.first?.detail == "Dolby Atmos (48 kHz, E-AC-3 JOC). Protected stream (FairPlay): macOS plays it, and Vespertine never sees the samples.")
        #expect(steps.first?.value == "protected")
        #expect(steps.contains { $0.detail.contains("protected (FairPlay)") })
        // A Dolby Atmos file has no such row.
        #expect(SystemRenderingView(rendering: SystemRendering(format: "Dolby Atmos", objectLayout: "9.1.6", spatial: true), device: nil).steps.first?.title == "Source")
    }

    @Test("Now Playing marks a protected Atmos stream as Dolby Atmos, and its stereo version by what arrived")
    func nowPlayingMark() {
        let track = StreamedSong(id: "247844430", title: "Atopos", album: "Fossora (Dolby Atmos)", albumId: "247844429", duration: 60, suffix: "flac")
            .transientTrack(provider: Tidal.providerID, account: "acct", sourceID: 7)
        var atmos = StreamDelivery(service: Tidal.name, quality: .max, asked: .max, codec: "E-AC-3 JOC", sampleRate: 48_000, isAtmos: true,
                                   fileExtension: "m3u8")
        atmos.protected = true
        #expect(FormatMark.nowPlaying(track, delivered: atmos) == FormatMark.of(codec: "Dolby Atmos", lossless: false, dsd: false, sampleRate: 48_000, bitDepth: nil))
        var stereo = StreamDelivery(service: Tidal.name, quality: .max, asked: .max, codec: "FLAC", bitDepth: 24, sampleRate: 96_000, fileExtension: "flac")
        stereo.atmosMix = .off
        #expect(FormatMark.nowPlaying(track, delivered: stereo) == FormatMark.of(codec: "FLAC", lossless: true, dsd: false, sampleRate: 96_000, bitDepth: 24))
    }
}
