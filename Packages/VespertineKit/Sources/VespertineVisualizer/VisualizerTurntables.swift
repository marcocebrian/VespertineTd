//
// Vespertine: the Vinyl style's turntables and the cameras that look at them. Each model is a deck with its own
// plinth, platter, mat, drive and controls, and its own tonearm geometry; the record and the arm themselves are the
// shared ones (VisualizerVinyl). Sizes are in the record's units (its radius 0.86, about 150 mm) with the plinth's top
// at z = 0 ("deck space"); the record's top is `recordHeight` above it, and the shaders' record space puts that at 0.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import simd

/// A model of turntable the Vinyl style can draw.
public enum VisualizerTurntable: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Vespertine's own: a graphite plinth with the ring of light set into it, a machined platter with strobe dots.
    case vespertine
    /// A direct-drive DJ deck: S-shaped arm, strobe lamp, start button, pitch fader, a pop-up target light.
    case studio
    /// A belt-drive audiophile deck: an oiled walnut plinth, a heavy platter turned by a belt, a carbon arm.
    case walnut
    /// A minimalist acrylic deck: a smoked slab on cones, a clear platter, a motor pod beside it, a record clamp.
    case acrylic
    /// A sixties radiogram: a teak cabinet, a champagne deck plate, a ribbed mat, a J-shaped arm, four speeds.
    case console

    public var id: String { rawValue }

    /// The deck's shape.
    public var deck: TurntableDeck {
        switch self {
        case .vespertine:
            TurntableDeck(model: 0, plinthMin: SIMD2(-1.16, -1.12), plinthMax: SIMD2(1.62, 1.12), plinthHeight: 0.26,
                          edge: 0.05, feet: 0.05, platterRadius: 0.95, platterBottom: 0.012, platterTop: 0.15,
                          matRadius: 0.90, matThickness: 0.006, pivot: TonearmGeometry.standard.pivot,
                          effectiveLength: TonearmGeometry.standard.effectiveLength, tube: .straight, finish: .aluminium,
                          cartridge: TonearmGeometry.standard.cartridge)
        case .studio:
            TurntableDeck(model: 1, plinthMin: SIMD2(-1.10, -1.12), plinthMax: SIMD2(1.50, 0.98), plinthHeight: 0.30,
                          edge: 0.025, feet: 0.07, platterRadius: 0.94, platterBottom: 0.012, platterTop: 0.15,
                          matRadius: 0.875, matThickness: 0.010, pivot: SIMD2(1.02, 0.66), effectiveLength: 230,
                          tube: .sShaped, finish: .aluminium, cartridge: SIMD3(0.02, 0.02, 0.02), counterweight: .dj)
        case .walnut:
            TurntableDeck(model: 2, plinthMin: SIMD2(-1.18, -1.02), plinthMax: SIMD2(1.54, 1.02), plinthHeight: 0.34,
                          edge: 0.02, feet: 0.06, platterRadius: 0.88, platterBottom: 0.04, platterTop: 0.25,
                          matRadius: 0.865, matThickness: 0.014, pivot: SIMD2(1.04, 0.62), effectiveLength: 227,
                          tube: .straight, finish: .black, cartridge: SIMD3(0.20, 0.10, 0.05), headshell: .integrated)
        case .acrylic:
            TurntableDeck(model: 3, plinthMin: SIMD2(-1.00, -1.00), plinthMax: SIMD2(1.56, 1.00), plinthHeight: 0.12,
                          edge: 0.012, feet: 0.12, platterRadius: 0.87, platterBottom: 0.03, platterTop: 0.25,
                          matRadius: 0, matThickness: 0, pivot: SIMD2(1.12, 0.66), effectiveLength: 242,
                          tube: .straight, finish: .aluminium, cartridge: SIMD3(0.55, 0.07, 0.06), counterweight: .ball,
                          headshell: .integrated)
        case .console:
            TurntableDeck(model: 4, plinthMin: SIMD2(-1.24, -1.14), plinthMax: SIMD2(1.60, 1.14), plinthHeight: 0.40,
                          edge: 0.03, feet: 0.04, platterRadius: 0.90, platterBottom: 0.012, platterTop: 0.12,
                          matRadius: 0.885, matThickness: 0.016, pivot: SIMD2(1.06, 0.62), effectiveLength: 227,
                          tube: .jShaped, finish: .gold, cartridge: SIMD3(0.55, 0.52, 0.46), headshell: .wide)
        }
    }

    /// The tonearm this deck has. Vespertine's is the standard one, as the top-down picture has always drawn it.
    public var tonearm: TonearmGeometry { self == .vespertine ? .standard : deck.tonearm }
}

/// A deck's measures (record units, deck space: the plinth's top at z = 0, the spindle at x = y = 0).
public struct TurntableDeck: Sendable, Equatable {
    /// The shader's number for the model (its plinth's material, its drive and controls).
    public var model: Int
    /// The plinth seen from above, and how deep it is; its edges' rounding; the feet under it.
    public var plinthMin: SIMD2<Double>
    public var plinthMax: SIMD2<Double>
    public var plinthHeight: Double
    public var edge: Double
    public var feet: Double
    /// The platter: its radius and the heights of its bottom and top above the plinth.
    public var platterRadius: Double
    public var platterBottom: Double
    public var platterTop: Double
    /// The mat on the platter (0 thick: the record lies on the platter itself).
    public var matRadius: Double
    public var matThickness: Double
    /// The tonearm: its pivot (from the spindle), effective length (mm), tube, finish and cartridge.
    public var pivot: SIMD2<Double>
    public var effectiveLength: Double
    public var tube: TonearmGeometry.Tube
    public var finish: TonearmGeometry.Finish
    public var cartridge: SIMD3<Float>
    public var counterweight: TonearmGeometry.Counterweight = .drum
    public var headshell: TonearmGeometry.Headshell = .standard

    /// A record's thickness (record units): 1.5 mm.
    public static let recordThickness = 1.5 * VinylGeometry.unitsPerMM

    /// The record's top above the plinth's top.
    public var recordHeight: Double { platterTop + matThickness + Self.recordThickness }
    /// Where the deck stands (deck space).
    public var floor: Double { -(plinthHeight + feet) }
    public var centre: SIMD2<Double> { (plinthMin + plinthMax) * 0.5 }
    public var halfSize: SIMD2<Double> { (plinthMax - plinthMin) * 0.5 }

    /// The album's cover on its stand to the deck's left, in the angled views, `amount` (0…1) of the way in from the
    /// left where it slides in. Mirrors `vdStandFrame` (VisualizerDeckShaders).
    public func coverStand(_ amount: Double) -> CoverStand {
        let slide = 1 - min(max(amount.isFinite ? amount : 0, 0), 1)
        let base = SIMD3(plinthMin.x - 0.98 - slide * 3.4, plinthMax.y - 0.78, floor)
        let f = simd_normalize(SIMD2(-0.12, -0.99))
        let across = SIMD3(-f.y, f.x, 0)
        let up = SIMD3(-f.x * sin(CoverStand.lean), -f.y * sin(CoverStand.lean), cos(CoverStand.lean))
        let face = simd_cross(across, up)
        let ledge = model == 4 ? 0.30 : model == 3 ? 0.026 : model == 2 ? 0.035 : 0.05
        let centre = base + SIMD3(0, 0, ledge) + up * CoverStand.halfSize + face * CoverStand.halfThickness
        return CoverStand(centre: centre, across: across, up: up, face: face)
    }

    public var tonearm: TonearmGeometry {
        TonearmGeometry(pivot: pivot, effectiveLength: effectiveLength, offsetAngle: 22 * .pi / 180,
                        plinthDepth: recordHeight / VinylGeometry.unitsPerMM, tube: tube, finish: finish, cartridge: cartridge,
                        counterweight: counterweight, headshell: headshell)
    }
}

/// The album's sleeve standing beside the deck (deck space: the plinth's top at z = 0).
public struct CoverStand: Sendable, Equatable {
    /// A 12-inch sleeve's half-width, its half-thickness, and how far back it leans (radians).
    public static let halfSize = 0.883
    public static let halfThickness = 0.0086
    public static let lean = 0.26
    public var centre: SIMD3<Double>
    /// Across its face, up it, and out of it.
    public var across: SIMD3<Double>
    public var up: SIMD3<Double>
    public var face: SIMD3<Double>

    /// Where a ray (deck space) meets its face, as across and up from its middle; nil if it misses.
    public func facePoint(origin: SIMD3<Double>, direction: SIMD3<Double>) -> SIMD2<Double>? {
        let denom = simd_dot(direction, face)
        guard denom < -1e-6 else { return nil }
        let plane = centre + face * Self.halfThickness
        let t = simd_dot(plane - origin, face) / denom
        guard t > 0 else { return nil }
        let w = origin + direction * t - centre
        let q = SIMD2(simd_dot(w, across), simd_dot(w, up))
        return abs(q.x) <= Self.halfSize && abs(q.y) <= Self.halfSize ? q : nil
    }
}

/// Where the Vinyl style looks at its turntable from.
public enum VisualizerVinylView: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Straight down, the whole deck in the window.
    case top
    /// From the front left and above, as a product photograph.
    case threeQuarter
    /// Low across the platter, the arm against the room.
    case eyeLevel
    /// Close on the headshell, following it in through the side.
    case stylus

    public var id: String { rawValue }
}

/// A camera round a point: its direction from it (azimuth from +x, anticlockwise; elevation), its distance and its
/// vertical field of view. Record space: x right, y away, z up, the record's top at z = 0.
public struct VinylCamera: Sendable, Equatable {
    public var target: SIMD3<Double>
    public var azimuth: Double
    public var elevation: Double
    public var distance: Double
    public var fov: Double

    /// Where it is, and its forward, right and up directions; tan(fov / 2).
    public struct Basis: Sendable, Equatable {
        public var position: SIMD3<Double>
        public var forward: SIMD3<Double>
        public var right: SIMD3<Double>
        public var up: SIMD3<Double>
        public var tanHalf: Double
    }

    public var basis: Basis {
        let ce = cos(elevation)
        let dir = SIMD3(cos(azimuth) * ce, sin(azimuth) * ce, sin(elevation))
        let forward = -dir
        let right = SIMD3(-sin(azimuth), cos(azimuth), 0)
        return Basis(position: target + dir * distance, forward: forward, right: right, up: simd_cross(right, forward),
                     tanHalf: tan(fov / 2))
    }

    /// Between two cameras, `t` of the way (0…1): the turn the short way round, the distance and the zoom evenly in
    /// proportion (so going from far and narrow, from above, to near and wide is a smooth dolly, not a lurch).
    public static func between(_ a: VinylCamera, _ b: VinylCamera, _ t: Double) -> VinylCamera {
        let t = min(max(t, 0), 1)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        let turn = remainder(b.azimuth - a.azimuth, 2 * .pi)
        let tanA = log(tan(a.fov / 2)), tanB = log(tan(b.fov / 2))
        return VinylCamera(target: a.target + (b.target - a.target) * t, azimuth: a.azimuth + turn * t,
                           elevation: mix(a.elevation, b.elevation), distance: exp(mix(log(a.distance), log(b.distance))),
                           fov: 2 * atan(exp(mix(tanA, tanB))))
    }

    /// The ray through a point of the window (y down, in the same units as `size`): where from and which way (record
    /// space).
    public func ray(at point: CGPoint, in size: CGSize) -> (origin: SIMD3<Double>, direction: SIMD3<Double>)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let b = basis
        let x = (2 * point.x - size.width) / size.height, y = (size.height - 2 * point.y) / size.height
        return (b.position, simd_normalize(b.forward + (b.right * x + b.up * y) * b.tanHalf))
    }

    /// Where a point of the window (y down, in the same units as `size`) looks, onto the record's top plane (z = 0);
    /// nil where it looks away from it.
    public func recordPoint(at point: CGPoint, in size: CGSize) -> SIMD2<Double>? {
        guard let rd = ray(at: point, in: size)?.direction, rd.z < -1e-6 else { return nil }
        let b = basis
        let t = -b.position.z / rd.z
        guard t > 0 else { return nil }
        let p = b.position + rd * t
        return SIMD2(p.x, p.y)
    }

    /// The camera for `view` of `deck` in a window of `size` (any units). Top: the whole deck framed straight down
    /// (with the sleeve beside it as far as `sleeve` says, 0…1, resting at `place`, and the song's title kept clear
    /// below, in the window's units); the stylus view looks at `stylus` (record space). The angled views take in the
    /// cover on its stand beside the deck as far as `stand` (0…1) says.
    public static func view(_ view: VisualizerVinylView, deck: TurntableDeck, size: CGSize, stylus: SIMD3<Double>,
                            sleeve: Double = 0, place: Double = 0, titleRoom: Double = 0, stand: Double = 0) -> VinylCamera {
        let aspect = max(Double(size.width), 1) / max(Double(size.height), 1)
        let h = deck.recordHeight
        let s = min(max(stand.isFinite ? stand : 0, 0), 1)
        let e = s * s * (3 - 2 * s)
        // With the stand: the middle moves toward it, and up to its sleeve; the frame widens to hold both.
        let c = deck.centre + SIMD2(-0.7, 0.15) * e
        let half = deck.halfSize + 0.16 + SIMD2(0.4, 0.15) * e
        switch view {
        case .top:
            let (centre, unit) = topFrame(deck: deck, size: size, sleeve: sleeve, place: place, titleRoom: titleRoom)
            return top(centre: centre, unit: unit, size: size)
        case .threeQuarter:
            let fov = 30 * Double.pi / 180
            let radius = simd_length(half) * 0.92
            let fit = min(fov, 2 * atan(tan(fov / 2) * aspect))
            return VinylCamera(target: SIMD3(c.x + 0.05, c.y - 0.05, -h - 0.05 + 0.1 * e), azimuth: -2.05, elevation: 0.62 - 0.08 * e,
                               distance: radius / sin(fit / 2), fov: fov)
        case .eyeLevel:
            let fov = 26 * Double.pi / 180
            let fit = min(1.25, max(0.7, aspect / 1.6))
            return VinylCamera(target: SIMD3(0.25 - 0.75 * e, 0.05 * e, 0.05 + 0.42 * e), azimuth: -1.35 - 0.1 * e,
                               elevation: 0.16 + 0.02 * e, distance: (4.6 + 2.9 * e) / fit, fov: fov)
        case .stylus:
            return VinylCamera(target: stylus + SIMD3(-0.05, 0, 0.035), azimuth: -2.45, elevation: 0.20, distance: 0.85,
                               fov: 30 * Double.pi / 180)
        }
    }

    /// Straight down from far off (nearly flat), the spindle at `centre` (window units, y down), `unit` window units to
    /// one record unit.
    public static func top(centre: CGPoint, unit: Double, size: CGSize) -> VinylCamera {
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1), unit = max(unit, 1e-3)
        let distance = 30.0
        let target = SIMD3((w / 2 - Double(centre.x)) / unit, (Double(centre.y) - h / 2) / unit, 0)
        return VinylCamera(target: target, azimuth: -.pi / 2, elevation: .pi / 2, distance: distance,
                           fov: 2 * atan(h / 2 / unit / distance))
    }

    /// The top view's framing as the window sees it: where the spindle is (window units, y down) and how many window
    /// units one record unit is. The plinth fills the window as far as it can; with the sleeve (`sleeve` 1) the deck
    /// moves right, and shrinks if it must, so the sleeve on its left fits, its bottom above the title.
    public static func topFrame(deck: TurntableDeck, size: CGSize, sleeve: Double = 0, place: Double = 0,
                                titleRoom: Double = 0) -> (centre: CGPoint, unit: Double) {
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1)
        let margin = 0.08
        let lo0 = deck.plinthMin - margin, hi0 = deck.plinthMax + margin
        func fit(lo: SIMD2<Double>, hi: SIMD2<Double>, room: Double) -> (CGPoint, Double) {
            let unit = max(1e-3, min(w * 0.96 / (hi.x - lo.x), (h - room) * 0.96 / (hi.y - lo.y)))
            let cx = w / 2 - (lo.x + hi.x) / 2 * unit
            let cy = (h - room) / 2 + (lo.y + hi.y) / 2 * unit
            return (CGPoint(x: cx, y: cy), unit)
        }
        let plain = fit(lo: lo0, hi: hi0, room: 0)
        let t = min(max(sleeve.isFinite ? sleeve : 0, 0), 1)
        guard t > 0 else { return (plain.0, plain.1) }
        let rest = VisualizerLayout.sleeveRest(place: CGFloat(place))
        let reach = Double(VisualizerLayout.sleeveReach(tilt: rest.tilt))
        let lo1 = SIMD2(min(lo0.x, Double(rest.x) - reach - 0.04), min(lo0.y, -reach - 0.04))
        let hi1 = SIMD2(hi0.x, max(hi0.y, reach + 0.04))
        let room = max(0, titleRoom.isFinite ? titleRoom : 0)
        let framed = fit(lo: lo1, hi: hi1, room: room)
        let e = t * t * (3 - 2 * t)
        let centre = CGPoint(x: plain.0.x + (framed.0.x - plain.0.x) * e, y: plain.0.y + (framed.0.y - plain.0.y) * e)
        return (centre, plain.1 + (framed.1 - plain.1) * e)
    }
}
