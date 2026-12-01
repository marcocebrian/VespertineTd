//
// Vespertine: the Vinyl style's turntable models and the cameras that look at them.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Foundation
import Testing
import simd
@testable import VespertineVisualizer

@Suite("Vinyl: turntables and cameras")
struct VisualizerTurntableTests {
    @Test("Settings without a turntable or a camera load as Vespertine's, from above; unknown ones fall back too")
    func settingsDefaults() throws {
        let old = try JSONDecoder().decode(VisualizerSettings.self, from: Data(#"{"style":"vinyl"}"#.utf8))
        #expect(old.turntable == .vespertine && old.vinylView == .top)
        let odd = try JSONDecoder().decode(VisualizerSettings.self, from: Data(#"{"turntable":"gramophone","vinylView":"drone"}"#.utf8))
        #expect(odd.turntable == .vespertine && odd.vinylView == .top)
        var s = VisualizerSettings()
        s.turntable = .walnut
        s.vinylView = .stylus
        let back = try JSONDecoder().decode(VisualizerSettings.self, from: JSONEncoder().encode(s))
        #expect(back.turntable == .walnut && back.vinylView == .stylus)
    }

    @Test("Every model's arm reaches from the lead-in to the innermost groove, its pivot on the plinth, clear of the platter")
    func armsReach() {
        for model in VisualizerTurntable.allCases {
            let arm = model.tonearm, deck = model.deck
            for mm in [VinylGeometry.musicOuterMM, VinylGeometry.musicInnermostMM] {
                let r = mm * VinylGeometry.unitsPerMM
                let tip = arm.stylus(yaw: arm.yaw(stylusRadius: r))
                #expect(abs(simd_length(tip) - r) < 1e-6, "\(model) at \(mm) mm")
            }
            #expect(arm.pivot.x > deck.plinthMin.x && arm.pivot.x < deck.plinthMax.x)
            #expect(arm.pivot.y > deck.plinthMin.y && arm.pivot.y < deck.plinthMax.y)
            #expect(simd_length(arm.pivot) > deck.platterRadius + 0.05, "\(model)")
        }
        #expect(VisualizerTurntable.vespertine.tonearm == .standard)
    }

    @Test("A camera's directions are at right angles, its right level with the deck")
    func basis() {
        let deck = VisualizerTurntable.studio.deck
        for view in VisualizerVinylView.allCases {
            let b = VinylCamera.view(view, deck: deck, size: CGSize(width: 1600, height: 1000), stylus: SIMD3(0.4, -0.3, 0)).basis
            #expect(abs(simd_length(b.forward) - 1) < 1e-9 && abs(simd_length(b.right) - 1) < 1e-9 && abs(simd_length(b.up) - 1) < 1e-9)
            #expect(abs(simd_dot(b.forward, b.right)) < 1e-9 && abs(simd_dot(b.forward, b.up)) < 1e-9)
            #expect(abs(b.right.z) < 1e-9 && b.up.z > 0)
        }
    }

    @Test("From above, the whole plinth is in the window, and a click finds the point of the record under it")
    func topFrame() {
        let size = CGSize(width: 1440, height: 900)
        for model in VisualizerTurntable.allCases {
            let deck = model.deck
            let cam = VinylCamera.view(.top, deck: deck, size: size, stylus: .zero)
            let (centre, unit) = VinylCamera.topFrame(deck: deck, size: size)
            for corner in [deck.plinthMin, deck.plinthMax] {
                let x = Double(centre.x) + corner.x * unit, y = Double(centre.y) - corner.y * unit
                #expect(x >= 0 && x <= Double(size.width) && y >= 0 && y <= Double(size.height), "\(model)")
            }
            // The spindle is where the frame says, and a point a record unit to its right is one unit out.
            let spindle = cam.recordPoint(at: centre, in: size)
            #expect(spindle.map { simd_length($0) < 1e-3 } ?? false)
            let right = cam.recordPoint(at: CGPoint(x: Double(centre.x) + unit, y: Double(centre.y)), in: size)
            #expect(right.map { abs($0.x - 1) < 2e-3 && abs($0.y) < 2e-3 } ?? false)
            // The same in points as in pixels.
            let half = cam.recordPoint(at: CGPoint(x: centre.x / 2, y: centre.y / 2), in: CGSize(width: 720, height: 450))
            #expect(half.map { simd_length($0) < 1e-3 } ?? false)
        }
    }

    @Test("Changing view glides there (or cuts, with Reduce Motion); the stylus view moves on only when the stylus drifts")
    func cameraMotion() {
        let deck = VisualizerTurntable.walnut.deck, size = CGSize(width: 1600, height: 1000)
        var m = VinylCameraMotion()
        func step(_ view: VisualizerVinylView, stylus: SIMD3<Double> = SIMD3(0.5, -0.4, 0), dt: Double = 1.0 / 60, calm: Bool = false) -> VinylCamera {
            m.step(view: view, deck: deck, size: size, stylus: stylus, sleeve: 0, place: 0, titleRoom: 0, dt: dt, calm: calm)
        }
        let top = step(.top)
        #expect(m.arrived)
        let first = step(.threeQuarter)
        #expect(!m.arrived && first != top)
        for _ in 0..<120 { _ = step(.threeQuarter) }
        #expect(m.arrived)
        #expect(step(.threeQuarter) == VinylCamera.view(.threeQuarter, deck: deck, size: size, stylus: .zero))
        _ = step(.top, calm: true)
        #expect(m.arrived)

        // The stylus view: a drift under 2 mm leaves it where it is.
        for _ in 0..<200 { _ = step(.stylus) }
        let settled = step(.stylus)
        let nudged = step(.stylus, stylus: SIMD3(0.5 + VinylGeometry.unitsPerMM, -0.4, 0))
        #expect(nudged == settled)
        _ = step(.stylus, stylus: SIMD3(0.5 + 3 * VinylGeometry.unitsPerMM, -0.4, 0))
        var moved = settled
        for _ in 0..<200 { moved = step(.stylus, stylus: SIMD3(0.5 + 3 * VinylGeometry.unitsPerMM, -0.4, 0)) }
        #expect(abs(moved.target.x - settled.target.x - 3 * VinylGeometry.unitsPerMM) < 1e-6)
    }

    @Test("The kept picture is the window's size up to its cap, then smaller in proportion")
    func keptSize() {
        #expect(VinylDeckRenderer.keptSize(for: CGSize(width: 1200, height: 800)) == SIMD2(1200, 800))
        let big = VinylDeckRenderer.keptSize(for: CGSize(width: 5120, height: 2880))
        #expect(Double(big.x * big.y) <= VinylDeckRenderer.maxKeptPixels)
        #expect(abs(Double(big.x) / Double(big.y) - 5120.0 / 2880) < 0.01)
    }
}
