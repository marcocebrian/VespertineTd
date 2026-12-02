//
// Vespertine: the Vinyl style's record and tonearm, as a cutting engineer and a turntable maker would have them. The
// album's songs are split into the sides of an LP and cut at their real lengths (so the bands between songs, the
// lead-out and the dead wax fall where they would), and the tonearm is a real one: a pivot, an effective length and an
// offset headshell, lifted and lowered by its cue when it has to move across the record.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import simd

/// The record's measures, in its own units (the record's radius is 0.86) and in millimetres.
public enum VinylGeometry {
    /// Record units per millimetre: a 12-inch LP's radius, 150 mm, is 0.86.
    public static let unitsPerMM = 0.86 / 150
    /// Where the music starts (after the lead-in) and where it may end at the latest (the standard's innermost groove).
    public static let musicOuterMM = 146.0
    public static let musicInnermostMM = 60.3
    /// The width of the band between two songs (a few turns at a wide pitch).
    public static let bandMM = 1.1
    /// The longest side that fills the record to its innermost groove; a shorter side is cut at a wider pitch and
    /// ends further out, though never before `shortestShare` of the way in.
    public static let sideCapacity = 24.0 * 60
    public static let shortestShare = 0.42
    /// A side is about this long at most, when an album is split into sides.
    public static let sideLength = 22.0 * 60
    /// A song cut alone on its side (a 12-inch single) spreads wider than it would on an LP, as a single's wider
    /// pitch does: at least this share of the way in, more for a longer song, the whole side from about 13 minutes.
    public static let singleShare = 0.45
}

/// One side of an LP: the songs cut on it, in order, and the one playing.
public struct VinylSide: Sendable, Equatable {
    /// Each song's length, in seconds.
    public var durations: [Double]
    /// The song playing (an index into `durations`).
    public var current: Int
    /// Which record and side this is (an album's songs give the same seed every time): its dust, its scratches and
    /// the texture of its music.
    public var seed: UInt32
    /// The song is alone on the side (a single), cut wider than on an LP.
    public var single: Bool

    public init(durations: [Double], current: Int, seed: UInt32 = 0, single: Bool = false) {
        let clean = durations.map { $0.isFinite && $0 > 0 ? $0 : 1 }
        self.durations = clean.isEmpty ? [1] : clean
        self.current = min(max(current, 0), self.durations.count - 1)
        self.seed = seed
        self.single = single && self.durations.count == 1
    }

    /// A song cut alone on its side: the needle starts at the edge at its start and reaches the run-out at its end.
    public static func single(duration: Double, seed: UInt32 = 0) -> VinylSide {
        VinylSide(durations: [duration], current: 0, seed: seed, single: true)
    }

    /// A side with one song on it, cut across the whole record (when nothing tells the songs around it).
    public static let whole = VinylSide(durations: [VinylGeometry.sideCapacity], current: 0)

    /// An album's songs (their lengths, in order) split into the sides of an LP, as a pressing would: as few sides as
    /// keep each within `VinylGeometry.sideLength`, the songs kept in order, the sides as even as they can be.
    public static func sides(of durations: [Double]) -> [Range<Int>] {
        let d = durations.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        guard !d.isEmpty else { return [] }
        let total = d.reduce(0, +)
        // From as many sides as the album's length needs, one more at a time until the longest fits (or each song
        // has its own).
        var count = min(d.count, max(1, Int((total / VinylGeometry.sideLength).rounded(.up))))
        while true {
            let split = partition(d, into: count)
            if count >= d.count || split.map({ d[$0].reduce(0, +) }).max()! <= VinylGeometry.sideLength { return split }
            count += 1
        }
    }

    /// `d` in `count` runs, in order, its longest run as short as it can be (linear partition: small, so a table).
    private static func partition(_ d: [Double], into count: Int) -> [Range<Int>] {
        let n = d.count
        var prefix = [0.0]
        for x in d { prefix.append(prefix.last! + x) }
        var best = Array(repeating: Array(repeating: Double.infinity, count: n + 1), count: count + 1)
        var cut = Array(repeating: Array(repeating: 0, count: n + 1), count: count + 1)
        best[0][0] = 0
        for k in 1...count {
            for i in k...n {
                for j in (k - 1)..<i where best[k - 1][j].isFinite {
                    let cost = max(best[k - 1][j], prefix[i] - prefix[j])
                    if cost < best[k][i] { best[k][i] = cost; cut[k][i] = j }
                }
            }
        }
        var ranges: [Range<Int>] = []
        var i = n
        for k in stride(from: count, to: 0, by: -1) {
            let j = cut[k][i]
            ranges.append(j..<i)
            i = j
        }
        return ranges.reversed()
    }

    /// The side of an album's songs that has song `index` on it.
    public static func side(of durations: [Double], playing index: Int, seed: UInt32 = 0) -> VinylSide {
        let sides = sides(of: durations)
        guard let at = sides.firstIndex(where: { $0.contains(index) }) else { return .whole }
        let range = sides[at]
        return VinylSide(durations: Array(durations[range]), current: index - range.lowerBound, seed: seed &+ UInt32(at) &* 7919)
    }

    // MARK: Where things are cut

    var total: Double { durations.reduce(0, +) }

    /// Where the music starts and ends (record units).
    var outer: Double { VinylGeometry.musicOuterMM * VinylGeometry.unitsPerMM }
    var inner: Double {
        let share = single ? min(VinylGeometry.singleShare + total / VinylGeometry.sideCapacity, 1)
                           : min(max(total / VinylGeometry.sideCapacity, VinylGeometry.shortestShare), 1)
        return (VinylGeometry.musicOuterMM - (VinylGeometry.musicOuterMM - VinylGeometry.musicInnermostMM) * share) * VinylGeometry.unitsPerMM
    }

    /// The music's own width (record units): the side less its bands.
    private var musicSpan: Double {
        max(outer - inner - Double(durations.count - 1) * VinylGeometry.bandMM * VinylGeometry.unitsPerMM, 0.01)
    }

    /// Where song `i` starts (record units).
    func start(of i: Int) -> Double {
        let before = durations.prefix(i).reduce(0, +)
        return outer - musicSpan * before / total - Double(i) * VinylGeometry.bandMM * VinylGeometry.unitsPerMM
    }

    /// The middles of the bands between songs (record units), outside in.
    var bands: [Double] {
        (1..<max(durations.count, 1)).map { start(of: $0) + 0.5 * VinylGeometry.bandMM * VinylGeometry.unitsPerMM }
    }

    /// Where the stylus is `progress` (0…1) through the song playing (record units).
    func stylusRadius(progress: Double) -> Double {
        let p = min(max(progress.isFinite ? progress : 0, 0), 1)
        return start(of: current) - musicSpan * durations[current] / total * p
    }
}

/// A tonearm: its geometry, which places it, and its looks. Models of turntable each have their own.
public struct TonearmGeometry: Sendable, Equatable {
    public enum Tube: Int, Sendable, CaseIterable { case straight = 0, sShaped = 1, jShaped = 2 }
    public enum Finish: Int, Sendable, CaseIterable { case aluminium = 0, black = 1, gold = 2 }
    public enum Counterweight: Int, Sendable, CaseIterable { case drum = 0, dj = 1, ball = 2 }
    public enum Headshell: Int, Sendable, CaseIterable { case standard = 0, wide = 1, integrated = 2 }

    /// The pivot's place, from the spindle (record units, y up).
    public var pivot: SIMD2<Double>
    /// Pivot to stylus, in millimetres.
    public var effectiveLength: Double
    /// The headshell's offset angle (radians), turning the cartridge toward the spindle.
    public var offsetAngle: Double
    /// The bearing's height above the record's top, and the plinth's depth below it (millimetres).
    public var pivotHeight: Double
    public var plinthDepth: Double
    public var tube: Tube
    public var finish: Finish
    /// The cartridge body's colour (linear RGB).
    public var cartridge: SIMD3<Float>
    /// Where the rest holds the arm when it's parked (radians, the pivot-to-stylus line's direction).
    public var restYaw: Double
    public var counterweight: Counterweight
    public var headshell: Headshell

    public init(pivot: SIMD2<Double>, effectiveLength: Double, offsetAngle: Double, pivotHeight: Double = 21,
                plinthDepth: Double = 30, tube: Tube = .straight, finish: Finish = .aluminium,
                cartridge: SIMD3<Float> = SIMD3(0.55, 0.04, 0.03), restYaw: Double = -.pi / 2 - 0.03,
                counterweight: Counterweight = .drum, headshell: Headshell = .standard) {
        self.pivot = pivot
        self.effectiveLength = effectiveLength
        self.offsetAngle = offsetAngle
        self.pivotHeight = pivotHeight
        self.plinthDepth = plinthDepth
        self.tube = tube
        self.finish = finish
        self.cartridge = cartridge
        self.restYaw = restYaw
        self.counterweight = counterweight
        self.headshell = headshell
    }

    /// A nine-inch arm as most decks have: 211.5 mm from the spindle, 230 mm long (an overhang of 18.5 mm), its
    /// headshell turned 22°.
    public static let standard = TonearmGeometry(pivot: SIMD2(1.08, 0.565), effectiveLength: 230, offsetAngle: 22 * .pi / 180)

    /// Pivot to stylus, in record units.
    public var length: Double { effectiveLength * VinylGeometry.unitsPerMM }

    /// Where the stylus is with the arm pointing `yaw`.
    public func stylus(yaw: Double) -> SIMD2<Double> { pivot + length * SIMD2(cos(yaw), sin(yaw)) }

    /// The arm's direction that puts the stylus on the record at radius `r`: of the two, the one nearer the rest,
    /// so it swings in from there. As close as it can get where it can't reach.
    public func yaw(stylusRadius r: Double) -> Double {
        let d = (pivot.x * pivot.x + pivot.y * pivot.y).squareRoot()
        let toSpindle = atan2(-pivot.y, -pivot.x)
        let c = min(max((d * d + length * length - r * r) / (2 * d * length), -1), 1)
        let a = acos(c)
        let one = toSpindle + a, other = toSpindle - a
        func gap(_ x: Double) -> Double { abs(remainder(x - restYaw, 2 * .pi)) }
        return gap(one) <= gap(other) ? one : other
    }
}

/// The tonearm's motion: it rides the groove while the record plays; to go anywhere else (a song chosen out of
/// order, a seek, the record's start, back to its rest) its cue lifts it, it swings across, and the cue's damping lowers
/// it gently. Paused, it waits lifted over its place.
struct TonearmMotion {
    /// The pivot-to-stylus line's direction (radians), and the stylus's height above the record (mm).
    private(set) var yaw: Double
    private(set) var lift: Double = 0
    private var yawSpeed: Double = 0
    private var started = false

    /// How high the cue lifts the arm (mm), and how far off its place it may be before it must be lifted to get there
    /// (radians: about a millimetre at the stylus).
    static let cueHeight = 8.0
    static let lifted = 7.4
    static let slack = 0.012

    init(rest: Double) { yaw = rest }

    /// Moves the arm toward `target` (a direction for the arm; nil: back to its rest), down on the record when
    /// `playing`, for `dt` seconds. With `calm` (Reduce Motion) it's simply there. `ride`: the record's warp under
    /// the stylus while it plays (mm).
    mutating func step(toward target: Double?, rest: Double, playing: Bool, ride: Double, dt: Double, calm: Bool) {
        let want = target ?? rest
        let down = target == nil || playing           // on its rest, or on the record
        let dt = min(max(dt, 0), 0.1)
        if !started || calm {
            started = true
            yaw = want
            yawSpeed = 0
            lift = down ? (target != nil ? ride : 0) : Self.cueHeight
            return
        }
        let off = abs(want - yaw)
        let riding = lift < 0.6 && target != nil && playing
        if riding && off < Self.slack {
            // In the groove: the record carries it (across a band between songs too, a millimetre in a moment).
            yaw += (want - yaw) * (1 - exp(-dt / 0.12))
            yawSpeed = 0
            lift = ride
            return
        }
        if off >= Self.slack * 0.5 && lift < Self.lifted {
            // It has somewhere to go: up first, on the cue (quick, a third of a second).
            lift += (Self.cueHeight - lift) * (1 - exp(-dt / 0.09))
            return
        }
        if off >= Self.slack * 0.3 {
            // Across, by hand's pace: a spring that arrives without overshoot.
            let omega = 4.2
            let x = yaw - want
            let accel = -omega * omega * x - 2 * omega * yawSpeed
            yawSpeed += accel * dt
            yaw += yawSpeed * dt
            if abs(yaw - want) < Self.slack * 0.3 && abs(yawSpeed) < 0.02 { yaw = want; yawSpeed = 0 }
            lift += (Self.cueHeight - lift) * (1 - exp(-dt / 0.09))
            return
        }
        yaw = want
        yawSpeed = 0
        if down {
            // The cue's damping lowers it, slowing as it nears the record (about a second and a half).
            let floor = target != nil ? ride : 0
            lift = floor + (lift - floor) * exp(-dt / 0.3)
            if lift - floor < 0.05 { lift = floor }
        } else {
            lift += (Self.cueHeight - lift) * (1 - exp(-dt / 0.09))
        }
    }
}

/// Mirrors `struct VyU` in VisualizerVinylShaders: the record, the tonearm and its pose.
struct VinylUniforms {
    var rec0 = SIMD4<Float>.zero     // angle, outer, inner, seed
    var rec1 = SIMD4<Float>.zero     // band count, wear, eccentric, warp
    var tint = SIMD4<Float>.zero     // vinyl colour, has art
    var gaps: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var arm0 = SIMD4<Float>.zero     // pivot, length (mm), offset
    var arm1 = SIMD4<Float>.zero     // height, base, tube, finish
    var arm2 = SIMD4<Float>.zero     // cartridge, rest yaw
    var pose = SIMD4<Float>.zero     // yaw, lift, arm shown, unused
    var arm3 = SIMD4<Float>.zero     // counterweight, headshell

    init(angle: Double, side: VinylSide, hasArt: Bool, arm: TonearmGeometry, yaw: Double, lift: Double, armShown: Bool) {
        let seed = Float(side.seed % 997) * 0.731 + 1.3
        rec0 = SIMD4(Float(angle), Float(side.outer), Float(side.inner), seed)
        let bands = Array(side.bands.prefix(32))
        rec1 = SIMD4(Float(bands.count), 0.3, Float(0.15 * VinylGeometry.unitsPerMM), 0.0006)
        tint = SIMD4(0.012, 0.012, 0.013, hasArt ? 1 : 0)
        withUnsafeMutableBytes(of: &gaps) { raw in
            let slots = raw.bindMemory(to: Float.self)
            for i in 0..<32 { slots[i] = i < bands.count ? Float(bands[i]) : 0 }
        }
        arm0 = SIMD4(Float(arm.pivot.x), Float(arm.pivot.y), Float(arm.effectiveLength), Float(arm.offsetAngle))
        arm1 = SIMD4(Float(arm.pivotHeight), Float(arm.plinthDepth), Float(arm.tube.rawValue), Float(arm.finish.rawValue))
        arm2 = SIMD4(arm.cartridge, Float(arm.restYaw))
        pose = SIMD4(Float(yaw), Float(lift), armShown ? 1 : 0, 0)
        arm3 = SIMD4(Float(arm.counterweight.rawValue), Float(arm.headshell.rawValue), 0, 0)
    }
}

/// What the tonearm's cached shadows were drawn for (Vinyl).
struct VinylShadowKey: Equatable {
    var size: SIMD2<Int>
    var place: SIMD4<Float>
    var arm: TonearmGeometry
    var yaw: Double
    var lift: Double

    /// Whether shadows drawn for this key still serve `now`: the same window and arm, the arm within about half a
    /// millimetre at the stylus.
    func stillGood(for now: VinylShadowKey) -> Bool {
        size == now.size && place == now.place && arm == now.arm && abs(yaw - now.yaw) < 0.002 && abs(lift - now.lift) < 0.5
    }
}
