//
// Vespertine: the album stage, a library of albums shown as things you could pick up (sleeves in a carousel, CDs in
// their jewel cases, records half out of their sleeves, a shelf of spines, a crate to flip through). This file is
// the numbers only: where each album stands, where the camera is, how the row moves under a hand, and what a click
// lands on. The Metal half is AlbumStageRenderer.
//
// The stage's space: x to the right, y up, z towards the viewer, one unit the side of a cover (a 12-inch sleeve, or
// the height of a jewel case). Albums stand on y = 0.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import simd

/// How the albums are shown.
public enum AlbumStageStyle: String, CaseIterable, Sendable, Codable {
    /// Covers standing in a row that turns past the one in front.
    case carousel
    /// The same row, of CDs in jewel cases; the one in front has its disc half out.
    case cases
    /// The same row, of LPs; each record peeks from its sleeve and the one in front slides out.
    case records
    /// A bookcase of CD spines; the chosen one comes off the shelf and turns to face the viewer.
    case shelf
    /// A crate of LPs to flip through from the front.
    case crate

    /// Albums stand in one row, side by side.
    public var isRow: Bool { self == .carousel || self == .cases || self == .records }
    /// The thing an album is drawn as.
    public var medium: AlbumStageMedium {
        switch self {
        case .carousel: .cover
        case .cases, .shelf: .compactDisc
        case .records, .crate: .record
        }
    }
}

public enum AlbumStageMedium: Sendable, Equatable {
    case cover, compactDisc, record

    /// The size of the thing that holds the cover: its width, its height and its depth.
    public var size: SIMD3<Float> {
        switch self {
        // A card with the cover on it.
        case .cover: SIMD3(1, 1, 0.010)
        // A jewel case: 142 × 125 × 10.4 mm.
        case .compactDisc: SIMD3(1.136, 1, 0.083)
        // A 12-inch sleeve: 315 mm square, a few millimetres deep with a record in it.
        case .record: SIMD3(1, 1, 0.014)
        }
    }

    /// The radius of the disc inside (a CD is 120 mm across in a 125 mm case; an LP 302 mm in a 315 mm sleeve).
    public var discRadius: Float {
        switch self {
        case .cover: 0
        case .compactDisc: 0.48
        case .record: 0.479
        }
    }
}

/// One album on the stage.
public struct AlbumStageItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String
    /// The key of the album's picture in the artwork store; nil when it has none (yet).
    public var artworkKey: String?
    /// The pictures of the album's other editions, best first: tried in turn when no file of `artworkKey` decodes.
    public var otherArtworkKeys: [String]
    /// `artworkKey` is another edition's picture: the album shown (the family's first edition) has none of its own.
    public var artworkKeyFromOtherEdition: Bool
    public init(id: String, title: String, artist: String, artworkKey: String? = nil, otherArtworkKeys: [String] = [],
                artworkKeyFromOtherEdition: Bool = false) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artworkKey = artworkKey
        self.otherArtworkKeys = otherArtworkKeys
        self.artworkKeyFromOtherEdition = artworkKeyFromOtherEdition
    }

    /// A number of the album's own (0…1), the same every time: its place in a crate is never quite square, its
    /// record's scuffs are its own.
    public var seed: Float {
        var h: UInt32 = 2_166_136_261
        for b in id.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Float(h % 10_007) / 10_007
    }
}

/// Where one album stands.
public struct AlbumStagePose: Sendable, Equatable {
    public var index: Int
    /// The middle of its bottom edge.
    public var position: SIMD3<Float>
    /// Turned about the vertical (radians; positive brings its left edge towards the viewer), then tipped about its
    /// bottom edge (positive: its top towards the viewer).
    public var yaw: Float
    public var pitch: Float
    /// 1 for the album chosen, 0 for the others, between while the row moves.
    public var focus: Float
    /// How far its disc is out of it, in discs' widths, and which way (in the album's own plane).
    public var slide: Float
    public var slideDirection: SIMD2<Float>
    /// 0 fully lit, 1 gone into the dark of the room.
    public var dim: Float

    /// From the album's own space (its bottom edge's middle at the origin, facing +z) to the stage's.
    public var matrix: simd_float4x4 {
        .translation(position) * .rotationY(yaw) * .rotationX(pitch)
    }
}

public struct AlbumStageCamera: Sendable, Equatable {
    public var eye: SIMD3<Float>
    public var target: SIMD3<Float>
    /// The vertical field of view (radians).
    public var fieldOfView: Float

    public func viewProjection(aspect: Float) -> simd_float4x4 {
        .perspective(fieldOfView: fieldOfView, aspect: max(aspect, 0.01), near: 0.1, far: 60) * .look(from: eye, at: target)
    }
}

// MARK: - Where everything stands

public struct AlbumStageLayout: Sendable, Equatable {
    public var style: AlbumStageStyle
    /// The view's width over its height.
    public var aspect: Float
    /// Reduce Motion: nothing flies; the chosen album is simply shown.
    public var calm = false

    public init(style: AlbumStageStyle, aspect: Float, calm: Bool = false) {
        self.style = style
        self.aspect = min(max(aspect, 0.4), 5)
        self.calm = calm
    }

    static let fieldOfView: Float = 28 * .pi / 180
    /// The height seen at distance 1 from the eye.
    static var slope: Float { 2 * tan(fieldOfView / 2) }

    // MARK: The row (carousel, cases, records)

    /// How far to the side the first album from the front stands, and each one after it.
    var firstStep: Float { style.medium.size.x * 0.88 }
    var nextStep: Float { style == .cases ? 0.27 : 0.30 }
    /// How far the albums at the sides turn (radians) and stand back.
    static let sideTurn: Float = 62 * .pi / 180
    static let sideDepth: Float = 1.0
    /// Room made on the right of the album in front for its disc.
    var discRoom: Float { style == .carousel ? 0 : 0.42 }

    /// How far the row's camera stands back: the cover in front is about half the view's height, and a narrow view
    /// still shows a neighbour each side.
    var rowDistance: Float {
        let tall: Float = 2.05
        let wide: Float = (style == .carousel ? 2.7 : 3.2) / aspect
        return max(tall, wide) / Self.slope
    }

    /// How many albums each side of the front are drawn.
    public var reach: Int {
        switch style {
        case .carousel, .cases, .records:
            let half = (rowDistance + Self.sideDepth) * Self.slope * aspect / 2
            return min(max(Int(((half - firstStep) / nextStep).rounded(.up)) + 2, 3), 16)
        case .shelf:
            return perRow * 2
        case .crate:
            return 26
        }
    }

    // MARK: The shelf

    /// The height of a shelf (a case and the room over it) and the width a case takes on it.
    static let shelfPitch: Float = 1.26
    static let spinePitch: Float = 0.0865
    static let boardThickness: Float = 0.055
    static let shelfDepth: Float = 1.25
    /// How many shelves fill the view's height.
    static let shelvesInView: Float = 2.55
    var shelfDistance: Float { Self.shelvesInView * Self.shelfPitch / Self.slope }
    var shelfViewWidth: Float { Self.shelvesInView * Self.shelfPitch * aspect }
    /// The share of the view's width kept on the left for the album taken off the shelf.
    var heroShare: Float { aspect < 1.15 ? 0 : 0.34 }
    /// The shelf's left and right ends.
    var shelfSpan: ClosedRange<Float> {
        let w = shelfViewWidth
        let left = -w / 2 + w * heroShare + (heroShare > 0 ? 0.02 : 0.12)
        return left...(w / 2 - 0.12)
    }
    /// How many cases stand on one shelf.
    public var perRow: Int {
        max(Int(((shelfSpan.upperBound - shelfSpan.lowerBound) / Self.spinePitch).rounded(.down)), 4)
    }

    /// The shelf the view is centred on (fractions between shelves), with `position` chosen in `count` albums.
    func shelfRow(position: Double, count: Int) -> Float {
        let rows = max((count + perRow - 1) / perRow, 1)
        let row = Float(position) / Float(perRow) - 0.5 + 0.5 / Float(perRow)
        // The bookcase's top stays at the top of the view, and a long library never scrolls past its last shelf.
        let top: Float = 0.62
        return min(max(row, top), max(Float(rows - 1) - 0.45, top))
    }

    // MARK: Poses

    /// The albums worth drawing with `position` chosen in a library of `count`.
    public func visible(around position: Double, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let lower: Int, upper: Int
        switch style {
        case .carousel, .cases, .records:
            lower = Int(position.rounded(.down)) - reach
            upper = Int(position.rounded(.up)) + reach
        case .shelf:
            let row = Int((shelfRow(position: position, count: count) + 0.5).rounded(.down))
            lower = min((row - 2) * perRow, Int(position.rounded(.down)))
            upper = max((row + 3) * perRow - 1, Int(position.rounded(.up)))
        case .crate:
            lower = Int(position.rounded(.down)) - 5
            upper = Int(position.rounded(.up)) + reach
        }
        let first = min(max(lower, 0), count - 1), last = min(max(upper, 0), count - 1)
        return first..<(last + 1)
    }

    /// Where album `index` stands with `position` chosen. `settled`: 1 once the row has come to rest on an album, 0
    /// while it moves (an album leaves its shelf, and a disc its sleeve, only once the row rests). `seed`: the
    /// album's own number (0…1).
    public func pose(index: Int, position: Double, count: Int, settled: Float = 1, seed: Float = 0.5) -> AlbumStagePose {
        let offset = Float(Double(index) - position)
        let distance = abs(offset)
        let side: Float = offset < 0 ? -1 : 1
        let near = min(distance, 1), far = max(distance - 1, 0)
        let focus = Self.smooth(1 - near)
        let rest = calm ? 1 : settled
        switch style {
        case .carousel, .cases, .records:
            let turn = Self.smooth(near)
            var x = side * (near * firstStep + far * nextStep)
            // The albums on the right move over for the disc that comes out of the one in front.
            if side > 0 { x += discRoom * turn }
            let z = -turn * Self.sideDepth - far * 0.035
            let yaw = -side * (turn * Self.sideTurn + min(far, 8) * 0.012)
            let peek: Float = style == .records ? 0.07 : 0
            let out: Float = style == .records ? 0.50 : style == .cases ? 0.44 : 0
            let edge = Float(reach) - distance
            return AlbumStagePose(index: index, position: SIMD3(x, 0, z), yaw: yaw, pitch: 0, focus: focus, slide: peek + (out - peek) * focus * Self.smooth(rest),
                                  slideDirection: SIMD2(1, 0),
                                  dim: min(max(0.10 * near + 0.055 * far, 1 - edge), 1))
        case .shelf:
            let column = index % perRow, row = index / perRow
            let slot = SIMD3(shelfSpan.lowerBound + (Float(column) + 0.5) * Self.spinePitch,
                             -Float(row) * Self.shelfPitch, -AlbumStageMedium.compactDisc.size.x / 2 + 0.02)
            // The chosen case comes forward a little at once, and all the way off the shelf when the row rests.
            let lift = focus * 0.16
            let fly = heroShare > 0 ? focus * Self.smooth(rest) : 0
            let camera = shelfCameraY(position: position, count: count)
            // As near as leaves the whole case in its share of the view.
            let heroDepth = min(1.4, max(shelfDistance - 1.30 / (heroShare * Self.slope * aspect), 0.5))
            let seen = (shelfDistance - heroDepth) * Self.slope * aspect
            let hero = SIMD3(-seen / 2 + seen * heroShare * 0.5, camera - 0.5, heroDepth)
            // Out of the shelf first, then across: the case never passes through its neighbours.
            let outFirst = Self.smooth(min(fly * 2.2, 1)), across = Self.smooth(max(fly * 1.6 - 0.6, 0))
            var place = slot + SIMD3(0, 0, lift + outFirst * 1.25)
            place = place + (hero - place) * across
            let yaw = (Float.pi / 2) * (1 - across) + 0.20 * across
            return AlbumStagePose(index: index, position: place, yaw: yaw, pitch: 0, focus: focus, slide: 0,
                                  slideDirection: SIMD2(1, 0), dim: 0)
        case .crate:
            // Behind the chosen sleeve the others lean back; the ones already passed have been flipped towards the
            // viewer and lie on one another at the crate's front, their backs up.
            let flipped = Self.smooth(min(max(-offset, 0), 1))
            let pitch = -0.21 + flipped * 1.50
            let gap: Float = 0.046
            // The passed ones pile up, each lying on the one flipped before it, short of the crate's front.
            let z = -max(offset, -1) * gap + flipped * 0.30 + max(-offset - 1, 0) * 0.05
            let jitter = (seed - 0.5)
            let x = jitter * 0.03 * (1 - focus)
            let yaw = jitter * 0.035 * (1 - focus)
            let dim = offset > 0 ? min(offset * 0.035, 0.85) : min(max(-offset - 1, 0) * 0.10, 0.5)
            return AlbumStagePose(index: index, position: SIMD3(x, 0, z), yaw: yaw, pitch: pitch, focus: focus,
                                  slide: 0.30 * focus * Self.smooth(rest), slideDirection: SIMD2(0, 1), dim: dim)
        }
    }

    func shelfCameraY(position: Double, count: Int) -> Float {
        -shelfRow(position: position, count: count) * Self.shelfPitch + 0.5
    }

    /// Where the camera is with `position` chosen. `pointer`: where the pointer is over the view (-1…1 across and
    /// up; zero when it isn't): the view leans a little towards it.
    public func camera(position: Double, count: Int, pointer: SIMD2<Float> = .zero) -> AlbumStageCamera {
        let lean = calm ? SIMD2<Float>.zero : pointer
        switch style {
        case .carousel, .cases, .records:
            // The disc that comes out shares the middle with its cover.
            let middle = discRoom * 0.40
            let d = rowDistance
            return AlbumStageCamera(eye: SIMD3(middle + lean.x * 0.10, 0.68 + lean.y * 0.05, d),
                                    target: SIMD3(middle, 0.30, 0), fieldOfView: Self.fieldOfView)
        case .shelf:
            let y = shelfCameraY(position: position, count: count)
            return AlbumStageCamera(eye: SIMD3(lean.x * 0.12, y + lean.y * 0.08, shelfDistance),
                                    target: SIMD3(0, y, 0), fieldOfView: Self.fieldOfView)
        case .crate:
            let back = max(1, 1.45 / aspect)
            // The whole crate, under the album's name at the top of the view.
            return AlbumStageCamera(eye: SIMD3(lean.x * 0.12, 0.50 + 2.35 * back + lean.y * 0.06, 0.50 + 4.50 * back),
                                    target: SIMD3(0, 0.65, 0.12), fieldOfView: Self.fieldOfView)
        }
    }

    static func smooth(_ t: Float) -> Float {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    // MARK: What a click lands on

    /// The album under `point` (0…1 across the view from its left, and down from its top), nearest the eye first.
    public func hit(_ point: SIMD2<Float>, poses: [AlbumStagePose], camera: AlbumStageCamera) -> Int? {
        let viewProjection = camera.viewProjection(aspect: aspect)
        let size = style.medium.size
        let clip = SIMD2(point.x * 2 - 1, 1 - point.y * 2)
        var best: (index: Int, depth: Float)?
        for pose in poses {
            let m = viewProjection * pose.matrix
            // Its front, and the side that shows on a shelf (its spine).
            let front: [SIMD3<Float>] = [SIMD3(-size.x / 2, 0, size.z / 2), SIMD3(size.x / 2, 0, size.z / 2),
                                         SIMD3(size.x / 2, size.y, size.z / 2), SIMD3(-size.x / 2, size.y, size.z / 2)]
            let spine: [SIMD3<Float>] = [SIMD3(-size.x / 2, 0, -size.z / 2), SIMD3(-size.x / 2, 0, size.z / 2),
                                         SIMD3(-size.x / 2, size.y, size.z / 2), SIMD3(-size.x / 2, size.y, -size.z / 2)]
            for quad in style == .shelf ? [front, spine] : [front] {
                let corners = quad.map { m * SIMD4($0, 1) }
                guard corners.allSatisfy({ $0.w > 0.001 }) else { continue }
                let flat = corners.map { SIMD2($0.x, $0.y) / $0.w }
                guard Self.contains(flat, clip) else { continue }
                let depth = corners.reduce(0) { $0 + $1.w } / 4
                if best == nil || depth < best!.depth { best = (pose.index, depth) }
            }
        }
        return best?.index
    }

    /// Whether `p` is inside the four-sided `quad` (its corners in order round it, either way).
    static func contains(_ quad: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool {
        var sign: Float = 0
        for i in 0..<quad.count {
            let a = quad[i], b = quad[(i + 1) % quad.count]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if cross == 0 { continue }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
        }
        return true
    }

    /// How many albums a scroll of `points` moves the row (a swipe to the left, or up a shelf, moves on).
    public func travel(points: SIMD2<Float>, viewHeight: Float) -> Double {
        let height = max(viewHeight, 100)
        switch style {
        case .carousel, .cases, .records:
            // One cover's width under the fingers moves one album.
            let cover = height / 2.2
            return Double(-points.x / (cover * 0.62))
        case .shelf:
            let shelf = height / Self.shelvesInView
            return Double(-points.y / shelf) * Double(perRow) + Double(-points.x / (shelf * Self.spinePitch / Self.shelfPitch))
        case .crate:
            return Double(-points.y / (height * 0.07)) + Double(-points.x / (height * 0.07))
        }
    }
}

// MARK: - How the row moves

/// The chosen album, as a place along the row (a fraction while it moves), and how it gets from one to the next: it
/// follows the fingers, and springs to the nearest album when they let go.
public struct AlbumStageMotion: Sendable, Equatable {
    public private(set) var position: Double = 0
    public private(set) var velocity: Double = 0
    /// The album the row is heading for (nil under the fingers).
    public private(set) var target: Double? = 0
    public var count: Int = 0 { didSet { clamp() } }
    /// 1 once the row has rested on an album a moment, 0 while it moves.
    public private(set) var settled: Double = 1
    private var travelled: Double = 0

    public init(count: Int = 0, position: Int = 0) {
        self.count = count
        self.position = Double(min(max(position, 0), max(count - 1, 0)))
        target = self.position
    }

    var last: Double { Double(max(count - 1, 0)) }
    /// The album chosen, or the nearest to where the row is.
    public var focused: Int { Int(min(max((target ?? position).rounded(), 0), last)) }
    /// Nothing left to draw: the row is where it is going and has settled.
    public var isResting: Bool { target == position && velocity == 0 && settled >= 1 }

    /// The fingers moved the row by `items` albums. Past either end it gives, and comes back.
    public mutating func drag(by items: Double) {
        target = nil
        var next = position + items
        if next < 0 || next > last {
            let over = next < 0 ? -next : next - last
            // Past the end the row follows less and less.
            let give = 0.6 * (1 - 1 / (over * 1.6 + 1))
            next = next < 0 ? -give : last + give
        }
        travelled += abs(next - position)
        position = next
        velocity = 0
    }

    /// The fingers let go: on to the nearest album.
    public mutating func release() {
        guard target == nil else { return }
        target = min(max(position.rounded(), 0), last)
    }

    /// One album on (or back), as an arrow key or a notch of a wheel does; several in a row add up.
    public mutating func step(by albums: Int) {
        go(to: Int((target ?? position.rounded())) + albums)
    }

    public mutating func go(to index: Int, animated: Bool = true) {
        let to = min(max(Double(index), 0), last)
        target = to
        if !animated {
            position = to
            velocity = 0
            settled = 1
        }
    }

    /// `dt` seconds on. A spring without overshoot takes the row to its album.
    public mutating func advance(by dt: Double) {
        let dt = min(max(dt, 0), 0.1)
        let before = position
        if let target {
            let omega = 13.0
            let x = position - target
            let decay = exp(-omega * dt)
            let carry = velocity + omega * x
            position = target + (x + carry * dt) * decay
            velocity = (velocity - carry * omega * dt) * decay
            if abs(position - target) < 0.0004 && abs(velocity) < 0.004 {
                position = target
                velocity = 0
            }
        }
        travelled += abs(position - before)
        // Settled a quarter of a second after the row stops moving, unsettled as soon as it moves much.
        let speed = dt > 0 ? travelled / dt : 0
        travelled = 0
        let still = target == position || (target != nil && abs(position - (target ?? 0)) < 0.02 && speed < 0.3)
        if still { settled = min(settled + dt / 0.28, 1) } else { settled = max(settled - dt / 0.10, 0) }
    }

    private mutating func clamp() {
        position = min(max(position, 0), last)
        if let t = target { target = min(max(t, 0), last) }
    }
}

// MARK: - Matrices

extension simd_float4x4 {
    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(t, 1)))
    }

    static func scale(_ s: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(s, 1))
    }

    static func rotationY(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
    }

    static func rotationX(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)))
    }

    static func rotationZ(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (SIMD4(c, s, 0, 0), SIMD4(-s, c, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
    }

    /// A right-handed view: the eye looks down its own -z at `target`, y up.
    static func look(from eye: SIMD3<Float>, at target: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(target - eye)
        let r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0)))
        let u = simd_cross(r, f)
        return simd_float4x4(columns: (SIMD4(r.x, u.x, -f.x, 0), SIMD4(r.y, u.y, -f.y, 0), SIMD4(r.z, u.z, -f.z, 0),
                                       SIMD4(-simd_dot(r, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)))
    }

    /// A right-handed perspective onto Metal's depth (0 near, 1 far).
    static func perspective(fieldOfView: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fieldOfView / 2)
        let x = y / aspect
        let z = far / (near - far)
        return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, z, -1), SIMD4(0, 0, z * near, 0)))
    }
}
