//
// Vespertine: the album stage (albums shown in 3D): where they stand, how the row moves, what a click lands on, and
// that every way of showing them draws.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Foundation
import Metal
import Testing
import simd
@testable import VespertineVisualizer

@Suite("Album stage")
@MainActor
struct AlbumStageTests {
    static let items = (0..<200).map { AlbumStageItem(id: "album-\($0)", title: "Title \($0)", artist: "Artist \($0 / 3)") }

    // MARK: Where things stand

    @Test("In a row the chosen album faces the viewer in the middle, its neighbours turn towards it and stand back, mirrored left and right",
          arguments: [AlbumStageStyle.carousel, .cases, .records])
    func rowPoses(style: AlbumStageStyle) {
        let layout = AlbumStageLayout(style: style, aspect: 1.6)
        let front = layout.pose(index: 10, position: 10, count: 200)
        #expect(front.position == SIMD3(0, 0, 0) && front.yaw == 0 && front.focus == 1 && front.dim == 0)
        let left = layout.pose(index: 9, position: 10, count: 200), right = layout.pose(index: 11, position: 10, count: 200)
        #expect(left.position.x < -0.5 && right.position.x > 0.5)
        #expect(left.position.z < -0.5 && right.position.z == left.position.z)
        // Each side's cover turns its face towards the middle.
        #expect(left.yaw > 0.8 && abs(right.yaw + left.yaw) < 1e-5)
        #expect(left.focus == 0 && left.dim > 0 && left.dim < 0.3)
        // The albums on the right make room for the disc that comes out of the one in front.
        let room = right.position.x + left.position.x
        #expect(style == .carousel ? abs(room) < 1e-5 : room > 0.3)
        // Further out they stand closer together, and the last ones are gone into the dark.
        let third = layout.pose(index: 13, position: 10, count: 200), fourth = layout.pose(index: 14, position: 10, count: 200)
        #expect(fourth.position.x - third.position.x < right.position.x - front.position.x)
        #expect(layout.pose(index: 10 + layout.reach, position: 10, count: 200).dim == 1)
    }

    @Test("A disc is out of the chosen album only once the row has come to rest; records peek from every sleeve")
    func discs() {
        let records = AlbumStageLayout(style: .records, aspect: 1.6), cases = AlbumStageLayout(style: .cases, aspect: 1.6)
        #expect(records.pose(index: 3, position: 3, count: 9, settled: 1).slide > 0.4)
        #expect(records.pose(index: 3, position: 3, count: 9, settled: 0).slide < 0.1)
        #expect(records.pose(index: 4, position: 3, count: 9).slide > 0.03)
        #expect(cases.pose(index: 3, position: 3, count: 9, settled: 1).slide > 0.35)
        #expect(cases.pose(index: 4, position: 3, count: 9).slide == 0)
        #expect(AlbumStageLayout(style: .carousel, aspect: 1.6).pose(index: 3, position: 3, count: 9).slide == 0)
        // Reduce Motion: the disc is simply out.
        #expect(AlbumStageLayout(style: .records, aspect: 1.6, calm: true).pose(index: 3, position: 3, count: 9, settled: 0).slide > 0.4)
    }

    @Test("Only the albums near the chosen one are drawn, however large the library")
    func visible() {
        for style in AlbumStageStyle.allCases {
            let layout = AlbumStageLayout(style: style, aspect: 1.6)
            let range = layout.visible(around: 5000.4, count: 100_000)
            #expect(range.contains(5000) && range.contains(5001))
            #expect(range.count < 260, "\(style): \(range.count) albums drawn")
            #expect(layout.visible(around: 0, count: 0).isEmpty)
            #expect(layout.visible(around: 0, count: 1) == 0..<1)
            #expect(layout.visible(around: 2, count: 3).upperBound == 3)
        }
    }

    @Test("The shelf fills rows left to right; the chosen case leaves its shelf for the left of the view once the row rests")
    func shelf() {
        let layout = AlbumStageLayout(style: .shelf, aspect: 1.6)
        let perRow = layout.perRow
        #expect(perRow > 20 && perRow < 60)
        let first = layout.pose(index: 0, position: 50, count: 200), second = layout.pose(index: 1, position: 50, count: 200)
        let below = layout.pose(index: perRow, position: 50, count: 200)
        #expect(abs(second.position.x - first.position.x - AlbumStageLayout.spinePitch) < 1e-4 && second.position.y == first.position.y)
        #expect(abs(below.position.x - first.position.x) < 1e-4 && abs(first.position.y - below.position.y - AlbumStageLayout.shelfPitch) < 1e-4)
        // On the shelf a case shows its spine.
        #expect(abs(first.yaw - .pi / 2) < 1e-5)
        // Chosen and at rest: off the shelf, to the left of it, towards the viewer and nearly facing them.
        let hero = layout.pose(index: 50, position: 50, count: 200, settled: 1)
        #expect(hero.position.x < layout.shelfSpan.lowerBound - 0.5 && hero.position.z > 1 && hero.yaw < 0.3)
        // Chosen but the row still moving: a little forward of its neighbours, still on the shelf.
        let moving = layout.pose(index: 50, position: 50, count: 200, settled: 0)
        let slot = layout.pose(index: 51, position: 50, count: 200)
        #expect(moving.position.z > slot.position.z + 0.1 && moving.position.z < slot.position.z + 0.3)
        #expect(abs(moving.yaw - .pi / 2) < 1e-5)
        // A narrow view has no room beside the shelf: the case stays on it.
        let narrow = AlbumStageLayout(style: .shelf, aspect: 0.9)
        #expect(narrow.heroShare == 0)
        #expect(narrow.pose(index: 5, position: 5, count: 200, settled: 1).position.z < 0)
    }

    @Test("The shelf's view follows the chosen album a shelf at a time, and never scrolls past the first or the last shelf")
    func shelfScrolls() {
        let layout = AlbumStageLayout(style: .shelf, aspect: 1.6)
        let perRow = layout.perRow, count = perRow * 20
        let top = layout.camera(position: 0, count: count).eye.y
        let next = layout.camera(position: Double(perRow * 5), count: count).eye.y
        let after = layout.camera(position: Double(perRow * 6), count: count).eye.y
        #expect(abs((next - after) - AlbumStageLayout.shelfPitch) < 1e-3)
        #expect(top > next)
        let last = layout.camera(position: Double(count - 1), count: count).eye.y
        let bottomShelf = -Float(19) * AlbumStageLayout.shelfPitch + 0.5
        #expect(last > bottomShelf && last < bottomShelf + AlbumStageLayout.shelfPitch)
        // One shelf of albums: the view stays on it wherever the chosen album is.
        #expect(layout.camera(position: 0, count: 10).eye.y == layout.camera(position: 9, count: 10).eye.y)
    }

    @Test("In the crate the sleeves behind the chosen one lean back and the ones passed are flipped towards the viewer")
    func crate() {
        let layout = AlbumStageLayout(style: .crate, aspect: 1.6)
        let chosen = layout.pose(index: 20, position: 20, count: 100), behind = layout.pose(index: 23, position: 20, count: 100)
        let passed = layout.pose(index: 18, position: 20, count: 100)
        #expect(chosen.pitch < 0 && behind.pitch == chosen.pitch && passed.pitch > 0.5)
        #expect(behind.position.z < chosen.position.z && passed.position.z > chosen.position.z + 0.2)
        #expect(behind.dim > 0 && chosen.dim == 0)
        // Its record comes up out of the chosen sleeve.
        #expect(chosen.slide > 0.2 && chosen.slideDirection == SIMD2(0, 1) && behind.slide == 0)
        // Each sleeve sits a little out of square, in its own way, the same every time.
        let a = layout.pose(index: 23, position: 20, count: 100, seed: 0.1), b = layout.pose(index: 23, position: 20, count: 100, seed: 0.9)
        #expect(a.yaw != b.yaw && a == layout.pose(index: 23, position: 20, count: 100, seed: 0.1))
    }

    @Test("An album's own number is the same every time and differs between albums")
    func seeds() {
        let a = AlbumStageItem(id: "one", title: "", artist: ""), b = AlbumStageItem(id: "two", title: "", artist: "")
        #expect(a.seed == AlbumStageItem(id: "one", title: "x", artist: "y").seed)
        #expect(a.seed != b.seed && (0..<1).contains(a.seed) && (0..<1).contains(b.seed))
    }

    // MARK: Clicks

    @Test("A click lands on the album drawn there: the one in front in the middle, its neighbours at the sides, nothing over the floor",
          arguments: [AlbumStageStyle.carousel, .cases, .records])
    func rowHits(style: AlbumStageStyle) {
        let layout = AlbumStageLayout(style: style, aspect: 1.6)
        let camera = layout.camera(position: 10, count: 200)
        let poses = layout.visible(around: 10, count: 200).map { layout.pose(index: $0, position: 10, count: 200) }
        // The chosen album's middle, projected.
        func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
            let c = camera.viewProjection(aspect: layout.aspect) * SIMD4(p, 1)
            return SIMD2(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5)
        }
        #expect(layout.hit(screen(SIMD3(0, 0.5, 0)), poses: poses, camera: camera) == 10)
        let left = poses.first { $0.index == 9 }!, right = poses.first { $0.index == 11 }!
        let leftMiddle = (left.matrix * SIMD4(-0.2, 0.5, 0, 1)), rightMiddle = (right.matrix * SIMD4(0.2, 0.5, 0, 1))
        #expect(layout.hit(screen(SIMD3(leftMiddle.x, leftMiddle.y, leftMiddle.z)), poses: poses, camera: camera) == 9)
        #expect(layout.hit(screen(SIMD3(rightMiddle.x, rightMiddle.y, rightMiddle.z)), poses: poses, camera: camera) == 11)
        #expect(layout.hit(SIMD2(0.5, 0.97), poses: poses, camera: camera) == nil)
        #expect(layout.hit(SIMD2(0.5, 0.01), poses: poses, camera: camera) == nil)
    }

    @Test("On the shelf a click on a spine lands on that case")
    func shelfHits() {
        let layout = AlbumStageLayout(style: .shelf, aspect: 1.6)
        let camera = layout.camera(position: 40, count: 200)
        let poses = layout.visible(around: 40, count: 200).map { layout.pose(index: $0, position: 40, count: 200) }
        for index in [0, 7, layout.perRow + 3, 44] {
            let pose = poses.first { $0.index == index }!
            // The middle of its spine.
            let w = pose.matrix * SIMD4(-AlbumStageMedium.compactDisc.size.x / 2, 0.5, 0, 1)
            let c = camera.viewProjection(aspect: layout.aspect) * w
            let point = SIMD2(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5)
            #expect(layout.hit(point, poses: poses, camera: camera) == index)
        }
    }

    // MARK: Motion

    @Test("The row follows the fingers, then springs to the nearest album without overshooting it")
    func dragAndRelease() {
        var motion = AlbumStageMotion(count: 100, position: 10)
        #expect(motion.isResting && motion.focused == 10)
        motion.drag(by: 2.4)
        #expect(abs(motion.position - 12.4) < 1e-9 && motion.target == nil && motion.focused == 12)
        motion.release()
        #expect(motion.target == 12)
        var highest = motion.position, lowest = motion.position
        for _ in 0..<240 {
            motion.advance(by: 1.0 / 120)
            highest = max(highest, motion.position)
            lowest = min(lowest, motion.position)
        }
        #expect(motion.position == 12 && motion.isResting)
        #expect(highest <= 12.4 + 1e-9 && lowest >= 12 - 1e-6)
    }

    @Test("Arrow keys add up while the row is still moving, and stop at the library's ends")
    func steps() {
        var motion = AlbumStageMotion(count: 5, position: 0)
        motion.step(by: 1)
        motion.advance(by: 1.0 / 60)
        motion.step(by: 1)
        motion.step(by: 1)
        #expect(motion.target == 3 && motion.focused == 3)
        motion.step(by: 9)
        #expect(motion.target == 4)
        motion.step(by: -20)
        #expect(motion.target == 0)
        for _ in 0..<300 { motion.advance(by: 1.0 / 60) }
        #expect(motion.position == 0 && motion.isResting)
    }

    @Test("Past either end the row gives a little and comes back")
    func ends() {
        var motion = AlbumStageMotion(count: 10, position: 9)
        motion.drag(by: 5)
        #expect(motion.position > 9 && motion.position < 9.6)
        motion.drag(by: 50)
        #expect(motion.position < 9.61)
        motion.release()
        for _ in 0..<300 { motion.advance(by: 1.0 / 60) }
        #expect(motion.position == 9)
        var start = AlbumStageMotion(count: 10, position: 0)
        start.drag(by: -3)
        #expect(start.position < 0 && start.position > -0.6)
    }

    @Test("Settled only once the row has rested a moment; unsettled as soon as it moves")
    func settles() {
        var motion = AlbumStageMotion(count: 100, position: 10)
        #expect(motion.settled == 1)
        motion.drag(by: 0.5)
        motion.advance(by: 1.0 / 60)
        motion.drag(by: 0.5)
        motion.advance(by: 1.0 / 60)
        for _ in 0..<12 { motion.drag(by: 0.3); motion.advance(by: 1.0 / 60) }
        #expect(motion.settled == 0)
        motion.release()
        for _ in 0..<600 { motion.advance(by: 1.0 / 60) }
        #expect(motion.settled == 1 && motion.isResting)
    }

    @Test("A library that shrinks keeps the row inside it; going somewhere without animation is there at once")
    func clamps() {
        var motion = AlbumStageMotion(count: 100, position: 80)
        motion.count = 20
        #expect(motion.position == 19 && motion.focused == 19)
        motion.go(to: 5, animated: false)
        #expect(motion.position == 5 && motion.isResting)
        motion.count = 0
        #expect(motion.position == 0 && motion.focused == 0)
    }

    @Test("A swipe of a cover's width moves the row about an album and a half; a swipe up the shelf moves a shelf of albums")
    func travel() {
        let row = AlbumStageLayout(style: .carousel, aspect: 1.6)
        let cover = Float(900) / 2.2
        let moved = row.travel(points: SIMD2(-cover, 0), viewHeight: 900)
        #expect(moved > 1.2 && moved < 2)
        #expect(row.travel(points: SIMD2(cover, 0), viewHeight: 900) == -moved)
        let shelf = AlbumStageLayout(style: .shelf, aspect: 1.6)
        let oneShelf = Float(900) / AlbumStageLayout.shelvesInView
        #expect(abs(shelf.travel(points: SIMD2(0, -oneShelf), viewHeight: 900) - Double(shelf.perRow)) < 0.01)
    }

    // MARK: Quality

    @Test("Slow frames step the quality down; quick ones bring it back, but not for ever")
    func pace() {
        var pace = AlbumStagePace()
        #expect(pace.quality == AlbumStageQuality(samples: 4, reflections: true))
        for _ in 0..<40 { pace.note(milliseconds: 2) }
        #expect(pace.level == 0)
        for _ in 0..<40 { pace.note(milliseconds: 25) }
        #expect(pace.level > 0)
        for _ in 0..<200 { pace.note(milliseconds: 25) }
        #expect(pace.quality == AlbumStageQuality(samples: 1, reflections: false))
        // Quick again: up a step at a time, twice at most (a Mac on the edge would otherwise go up and down for ever).
        for _ in 0..<2000 { pace.note(milliseconds: 1) }
        #expect(pace.level == AlbumStageQuality.ladder.count - 3)
    }

    // MARK: Covers

    @Test("A cover's colours are its own: the whole of it, and the part that stands furthest from that")
    func colours() {
        var cells = [SIMD3<Float>](repeating: SIMD3(0.1, 0.1, 0.4), count: 60)
        cells += [SIMD3<Float>](repeating: SIMD3(0.9, 0.2, 0.1), count: 4)
        let c = AlbumStageCover.colours(ofCells: cells)
        #expect(c.colour.z > c.colour.x && c.accent == SIMD3(0.9, 0.2, 0.1))
        // No picture: a quiet pair from the album's own number, the same every time.
        #expect(AlbumStageCover.colours(seed: 0.3).colour == AlbumStageCover.colours(seed: 0.3).colour)
        #expect(AlbumStageCover.colours(seed: 0.3).colour != AlbumStageCover.colours(seed: 0.7).colour)
    }

    @Test("A spine's words read on its ground, whatever the cover's colour")
    func spineInk() {
        func luminance(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        for grey in stride(from: Float(0), through: 1, by: 0.05) {
            let c = AlbumStageCover.spineColours(colour: SIMD3(repeating: grey), accent: SIMD3(1, 0, 0))
            #expect(abs(luminance(c.ink) - luminance(c.ground)) > 0.4, "grey \(grey)")
        }
        let image = AlbumStageCover.spine(title: "A Title Far Too Long To Fit On Any Spine Ever Pressed, Volume Two", artist: "An Artist",
                                         colour: SIMD3(0.2, 0.3, 0.5), accent: SIMD3(0.9, 0.8, 0.1))
        #expect(image?.width == AlbumStageCover.spineSize.width && image?.height == AlbumStageCover.spineSize.height)
        #expect(AlbumStageCover.spine(title: "", artist: "", colour: SIMD3(0.5, 0.5, 0.5), accent: SIMD3(0.5, 0.5, 0.5)) != nil)
    }

    @Test("A picture is cropped square about its middle and never enlarged")
    func squares() throws {
        let ctx = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let wide = try #require(ctx.makeImage())
        let small = try #require(AlbumStageCover.square(wide, side: 128))
        #expect(small.width == 128 && small.height == 128)
        let kept = try #require(AlbumStageCover.square(wide, side: 1024))
        #expect(kept.width == 200 && kept.height == 200)
    }

    // MARK: Drawing

    @Test("Every way of showing draws its albums: covers asked for once, a picture that isn't the empty room, the same again at rest",
          arguments: AlbumStageStyle.allCases)
    func draws(style: AlbumStageStyle) throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try #require(AlbumStageRenderer())
        renderer.style = style
        renderer.items = Self.items
        renderer.fixedQuality = AlbumStageQuality(samples: 4, reflections: true)
        renderer.motion.go(to: 40, animated: false)
        var asked: [String: Int] = [:]
        let device = renderer.device
        renderer.coverRequest = { item, side, spine in
            asked[item.id, default: 0] += 1
            #expect(spine == (style == .shelf))
            renderer.setCover(AlbumStageCover.prepare(image: nil, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                                      spine: spine, device: device), for: item.id)
        }
        let w = 320, h = 200
        _ = try #require(renderer.renderOffscreen(width: w, height: h, settled: true))
        let first = try #require(renderer.renderOffscreen(width: w, height: h, settled: true))
        let second = try #require(renderer.renderOffscreen(width: w, height: h, settled: true))
        #expect(asked["album-40"] == 1 && asked.values.allSatisfy { $0 == 1 })
        #expect(asked.count >= 5 && asked.count < 260)
        // Something stands in the room: many pixels are not the backdrop's.
        let corner = (first[0], first[1], first[2])
        var different = 0
        for i in stride(from: 0, to: first.count, by: 4)
        where abs(Int(first[i]) - Int(corner.0)) + abs(Int(first[i + 1]) - Int(corner.1)) + abs(Int(first[i + 2]) - Int(corner.2)) > 24 {
            different += 1
        }
        #expect(different > w * h / 20, "\(style): \(different) pixels drawn")
        // At rest nothing moves: the same picture, but for the film grain's last bit.
        var changed = 0
        for i in 0..<first.count where abs(Int(first[i]) - Int(second[i])) > 2 { changed += 1 }
        #expect(changed == 0)
        #expect(!renderer.needsFrame)
    }

    @Test("Nothing to draw once the row rests; a step, a new cover or a playing record asks for frames again")
    func drawsOnlyWhenMoving() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try #require(AlbumStageRenderer())
        renderer.style = .records
        renderer.items = Array(Self.items.prefix(12))
        _ = renderer.renderOffscreen(width: 160, height: 100, settled: true)
        _ = renderer.renderOffscreen(width: 160, height: 100, settled: true)
        #expect(!renderer.needsFrame)
        renderer.motion.step(by: 1)
        #expect(renderer.needsFrame)
        for _ in 0..<400 { _ = renderer.renderOffscreen(width: 160, height: 100) }
        #expect(!renderer.needsFrame && renderer.motion.focused == 1)
        // The chosen album is playing: its record turns.
        renderer.playing = "album-1"
        renderer.isPlaying = true
        _ = renderer.renderOffscreen(width: 160, height: 100)
        #expect(renderer.needsFrame)
        // Reduce Motion: it doesn't.
        renderer.calm = true
        _ = renderer.renderOffscreen(width: 160, height: 100)
        _ = renderer.renderOffscreen(width: 160, height: 100)
        #expect(!renderer.needsFrame)
    }

    // MARK: Pictures that arrive late, fail, or are never answered

    /// A plain square picture (what a stored cover decodes to).
    static func picture(side: Int = 64) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try #require(ctx.makeImage())
    }

    static func stage(items: [AlbumStageItem]) throws -> AlbumStageRenderer {
        let renderer = try #require(AlbumStageRenderer())
        renderer.style = .carousel
        renderer.items = items
        renderer.fixedQuality = AlbumStageQuality(samples: 1, reflections: false)
        return renderer
    }

    @Test("A cover's picture becomes a texture of its own values with its mipmaps, by the loader and, should that refuse, by hand")
    func pictureTextures() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let image = try Self.picture(side: 100)
        let made = AlbumStageCover.prepare(image: image, title: "T", artist: "A", seed: 0.3, side: 100, spine: false, device: device)
        #expect(made.hasPicture)
        let byHand = try #require(AlbumStageCover.uploaded(image, device: device))
        #expect(byHand.width == 100 && byHand.height == 100 && byHand.mipmapLevelCount > 1)
        var pixel = [UInt8](repeating: 0, count: 4)
        byHand.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(50, 50, 1, 1), mipmapLevel: 0)
        #expect(abs(Int(pixel[0]) - 204) <= 2 && abs(Int(pixel[1]) - 51) <= 2 && abs(Int(pixel[2]) - 26) <= 2 && pixel[3] == 255)
        // The smallest mipmap is the picture's average, which for one flat colour is that colour.
        var top = [UInt8](repeating: 0, count: 4)
        byHand.getBytes(&top, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: byHand.mipmapLevelCount - 1)
        #expect(abs(Int(top[0]) - 204) <= 3)
    }

    @Test("An album whose picture was not there when it was first drawn gets it once it is: a cover made without one is not the last word")
    func pictureArrivesLate() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let image = try Self.picture()
        let bare = (0..<5).map { AlbumStageItem(id: "album-\($0)", title: "T\($0)", artist: "A") }
        let renderer = try Self.stage(items: bare)
        let device = renderer.device
        var asked: [String: Int] = [:]
        renderer.coverRequest = { item, side, spine in
            asked[item.id, default: 0] += 1
            let have = item.artworkKey != nil ? image : nil
            renderer.setCover(AlbumStageCover.prepare(image: have, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                                      spine: spine, device: device), for: item.id)
        }
        for _ in 0..<3 { _ = renderer.renderOffscreen(width: 160, height: 100, settled: true) }
        #expect(renderer.hasPicture(of: "album-0") == false)
        // The library now knows their pictures.
        renderer.items = bare.map { AlbumStageItem(id: $0.id, title: $0.title, artist: $0.artist, artworkKey: "key-\($0.id)") }
        for _ in 0..<3 { _ = renderer.renderOffscreen(width: 160, height: 100, settled: true) }
        #expect((0..<5).allSatisfy { renderer.hasPicture(of: "album-\($0)") })
    }

    @Test("A picture that could not be had at the first try is asked for again, and shows when it comes")
    func failedPictureIsRetried() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let image = try Self.picture()
        let items = (0..<3).map { AlbumStageItem(id: "album-\($0)", title: "T\($0)", artist: "A", artworkKey: "key-\($0)") }
        let renderer = try Self.stage(items: items)
        let device = renderer.device
        var asked = 0
        renderer.coverRequest = { item, side, spine in
            if item.id == "album-0" { asked += 1 }
            // The first try finds no file (the scan has not written it yet); the second does.
            let have = item.id == "album-0" && asked < 2 ? nil : image
            renderer.setCover(AlbumStageCover.prepare(image: have, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                                      spine: spine, device: device), for: item.id)
        }
        for _ in 0..<700 { _ = renderer.renderOffscreen(width: 160, height: 100) }
        #expect(asked >= 2)
        #expect(renderer.hasPicture(of: "album-0"))
    }

    @Test("A picture that can never be had is not asked for over and over")
    func hopelessPictureGivesUp() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let items = [AlbumStageItem(id: "album-0", title: "T", artist: "A", artworkKey: "gone")]
        let renderer = try Self.stage(items: items)
        let device = renderer.device
        var asked = 0
        renderer.coverRequest = { item, side, spine in
            asked += 1
            renderer.setCover(AlbumStageCover.prepare(image: nil, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                                      spine: spine, device: device), for: item.id)
        }
        for _ in 0..<5000 { _ = renderer.renderOffscreen(width: 160, height: 100) }
        #expect(asked >= 1 && asked <= 8)
    }

    @Test("Requests nobody answered (the page was left while they ran) do not stop the stage asking for covers for good")
    func unansweredRequestsExpire() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let items = (0..<60).map { AlbumStageItem(id: "album-\($0)", title: "T\($0)", artist: "A", artworkKey: "key-\($0)") }
        let renderer = try Self.stage(items: items)
        renderer.motion.go(to: 30, animated: false)
        var asked = 0
        renderer.coverRequest = { _, _, _ in asked += 1 }   // never answered
        _ = renderer.renderOffscreen(width: 160, height: 100, settled: true)
        let first = asked
        #expect(first == AlbumStageRenderer.requestsAtOnce)
        for _ in 0..<2000 { _ = renderer.renderOffscreen(width: 160, height: 100) }
        #expect(asked > first, "still \(asked) requests after 2000 frames")
    }

    @Test("An empty page draws the empty room")
    func empty() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try #require(AlbumStageRenderer())
        for style in AlbumStageStyle.allCases {
            renderer.style = style
            #expect(renderer.renderOffscreen(width: 64, height: 40, settled: true) != nil)
            #expect(renderer.album(at: CGPoint(x: 10, y: 10), in: CGSize(width: 64, height: 40)) == nil)
        }
    }
}
