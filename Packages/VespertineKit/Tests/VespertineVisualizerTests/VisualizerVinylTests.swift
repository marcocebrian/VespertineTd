//
// Vespertine: the Vinyl style's sides of an LP and its tonearm's motion.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineVisualizer

@Suite("Vinyl: sides and tonearm")
struct VisualizerVinylTests {
    @Test("An album is split into as few sides as keep each under 22 minutes, songs in order, the sides even")
    func sides() {
        // 42½ minutes: two sides by length alone, but no split into two keeps both under 22 minutes, so three.
        let songs: [Double] = [300, 280, 310, 260, 290, 330, 270, 300, 220]
        let sides = VinylSide.sides(of: songs)
        #expect(sides.count == 3)
        #expect(sides.first?.lowerBound == 0 && sides.last?.upperBound == songs.count)
        for (a, b) in zip(sides, sides.dropFirst()) { #expect(a.upperBound == b.lowerBound) }
        let lengths = sides.map { songs[$0].reduce(0, +) }
        #expect(lengths.max()! <= 22 * 60)
        // A short album is one side; nothing is none.
        #expect(VinylSide.sides(of: [200, 210, 190]) == [0..<3])
        #expect(VinylSide.sides(of: []).isEmpty)
        // A song longer than a side has one to itself.
        #expect(VinylSide.sides(of: [1800, 200]).count == 2)
    }

    @Test("Songs are cut outside in at their lengths, with a band between each, and a short side ends further out")
    func cut() {
        let side = VinylSide(durations: [300, 200, 100], current: 1)
        let bands = side.bands
        #expect(bands.count == 2)
        #expect(side.outer > bands[0] && bands[0] > bands[1] && bands[1] > side.inner)
        // The stylus moves inward through the song, from its start to the next band.
        let start = side.stylusRadius(progress: 0), end = side.stylusRadius(progress: 1)
        #expect(start < bands[0] && end > bands[1] && start > end)
        // Ten minutes is cut at a wider pitch than a full side, but stops short of the innermost groove.
        let full = VinylSide(durations: [VinylGeometry.sideCapacity], current: 0)
        #expect(side.inner > full.inner)
        #expect(abs(full.inner - VinylGeometry.musicInnermostMM * VinylGeometry.unitsPerMM) < 1e-9)
        // The side playing a song, out of the whole album.
        let album: [Double] = [300, 280, 310, 260, 290, 330, 270, 300, 220]
        let third = VinylSide.side(of: album, playing: 7)
        #expect(third.durations == Array(album[VinylSide.sides(of: album)[2]]))
        #expect(third.durations[third.current] == 300)
    }

    @Test("A song cut alone starts at the record's edge at 0:00 and ends at the run-out, its side wider for a longer song")
    func single() {
        let song = VinylSide.single(duration: 240)
        #expect(song.single)
        #expect(abs(song.stylusRadius(progress: 0) - song.outer) < 1e-12)
        #expect(abs(song.stylusRadius(progress: 1) - song.inner) < 1e-12)
        #expect(abs(song.outer - VinylGeometry.musicOuterMM * VinylGeometry.unitsPerMM) < 1e-12)
        // Half way through the song, half way across its grooves.
        #expect(abs(song.stylusRadius(progress: 0.5) - (song.outer + song.inner) / 2) < 1e-12)
        // A longer song reaches further in; from about 13 minutes, all the way to the innermost groove.
        let long = VinylSide.single(duration: 600)
        #expect(long.inner < song.inner)
        let epic = VinylSide.single(duration: 1200)
        #expect(abs(epic.inner - VinylGeometry.musicInnermostMM * VinylGeometry.unitsPerMM) < 1e-12)
        // A single is cut wider than the same song as the only one on an LP side.
        #expect(song.inner < VinylSide(durations: [240], current: 0).inner)
        // Every song starts at the edge, wherever it is on its album.
        for d in [95.0, 180, 333, 512] {
            #expect(abs(VinylSide.single(duration: d).stylusRadius(progress: 0) - song.outer) < 1e-12)
        }
    }

    @Test("Settings without a record layout load as This Song; the album's sides are kept when chosen")
    func cutSetting() throws {
        let old = try JSONDecoder().decode(VisualizerSettings.self, from: Data(#"{"style":"vinyl"}"#.utf8))
        #expect(old.vinylCut == .song)
        var s = VisualizerSettings()
        s.vinylCut = .albumSide
        let back = try JSONDecoder().decode(VisualizerSettings.self, from: JSONEncoder().encode(s))
        #expect(back.vinylCut == .albumSide)
        let odd = try JSONDecoder().decode(VisualizerSettings.self, from: Data(#"{"vinylCut":"cassette"}"#.utf8))
        #expect(odd.vinylCut == .song)
    }

    @Test("The tonearm lifts on its cue to move, swings across, lowers gently, and rides the groove while it plays")
    func motion() {
        let geometry = TonearmGeometry.standard
        var arm = TonearmMotion(rest: geometry.restYaw)
        let rest = geometry.restYaw
        let start = geometry.yaw(stylusRadius: 0.837)
        // First frame: parked on its rest.
        arm.step(toward: nil, rest: rest, playing: false, ride: 0, dt: 1 / 60, calm: false)
        #expect(arm.yaw == rest && arm.lift == 0)
        // Play: it lifts before it moves.
        arm.step(toward: start, rest: rest, playing: true, ride: 0, dt: 1 / 60, calm: false)
        #expect(arm.lift > 0 && arm.yaw == rest)
        var maxLift = 0.0
        var touchedAt: Double?
        var t = 0.0
        while t < 6 {
            arm.step(toward: start, rest: rest, playing: true, ride: 0, dt: 1 / 60, calm: false)
            t += 1 / 60
            maxLift = max(maxLift, arm.lift)
            // Once up, never lowered onto the record away from where it's going.
            if maxLift > 7 && arm.lift < 1 { #expect(abs(arm.yaw - start) < 0.01) }
            if touchedAt == nil && arm.lift == 0 { touchedAt = t }
        }
        #expect(maxLift > 7)
        #expect(abs(arm.yaw - start) < 1e-9 && arm.lift == 0)
        // About two or three seconds from rest to the record, as a cue lever is.
        #expect((touchedAt ?? 99) > 1.2 && (touchedAt ?? 99) < 4.5)
        // Playing on: the groove carries it, down all the while.
        for i in 1...120 {
            let r = 0.837 - Double(i) * 0.00005
            arm.step(toward: geometry.yaw(stylusRadius: r), rest: rest, playing: true, ride: 0.2, dt: 1 / 60, calm: false)
            #expect(arm.lift == 0.2)
        }
        // Paused: it waits lifted over its place.
        let here = arm.yaw
        for _ in 0..<60 { arm.step(toward: here, rest: rest, playing: false, ride: 0, dt: 1 / 60, calm: false) }
        #expect(arm.lift > 7 && abs(arm.yaw - here) < 1e-9)
        // Reduce Motion: it's simply there.
        arm.step(toward: nil, rest: rest, playing: false, ride: 0, dt: 1 / 60, calm: true)
        #expect(arm.yaw == rest && arm.lift == 0)
    }

    @Test("The light ring is on by default, and settings saved before it existed keep it on")
    func lightRing() throws {
        #expect(VisualizerSettings().lightRing)
        let old = try JSONDecoder().decode(VisualizerSettings.self, from: Data(#"{"style":"vinyl","tonearm":false}"#.utf8))
        #expect(old.lightRing && !old.tonearm)
        var off = VisualizerSettings()
        off.lightRing = false
        let back = try JSONDecoder().decode(VisualizerSettings.self, from: JSONEncoder().encode(off))
        #expect(!back.lightRing)
    }

    @Test("The uniforms the shader reads are laid out as it expects")
    func uniforms() {
        #expect(MemoryLayout<VinylUniforms>.stride == 16 * 16)
        let side = VinylSide(durations: [100, 100, 100], current: 0)
        let u = VinylUniforms(angle: 1, side: side, hasArt: true, arm: .standard, yaw: -2, lift: 3, armShown: true)
        #expect(u.rec1.x == 2 && u.gaps.0.x == Float(side.bands[0]) && u.gaps.0.z == 0)
        #expect(u.pose == SIMD4(-2, 3, 1, 0))
    }
}
