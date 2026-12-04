//
// Vespertine: draws the album stage (AlbumStage's numbers, AlbumStageShaders' materials) with Metal: a few dozen
// small meshes a frame, multisampled at the display's own resolution, and only while something moves.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Metal
import MetalKit
import QuartzCore
import os
import simd

/// Mirrors `struct ASFrame` (AlbumStageShaders).
struct AlbumStageFrameUniforms {
    var viewProjection = matrix_identity_float4x4
    var eye = SIMD4<Float>.zero
    var view = SIMD4<Float>.zero
    var backdrop = SIMD4<Float>.zero
    var glow = SIMD4<Float>.zero
}

/// Mirrors `struct ASDraw` (AlbumStageShaders).
struct AlbumStageDrawUniforms {
    var model = matrix_identity_float4x4
    var ax = SIMD4<Float>(1, 0, 0, 0)
    var ay = SIMD4<Float>(0, 1, 0, 0)
    var az = SIMD4<Float>(0, 0, 1, 0)
    var size = SIMD4<Float>(1, 1, 1, 0)
    var p = SIMD4<Float>.zero
    var tint = SIMD4<Float>.zero
    var tint2 = SIMD4<Float>.zero
    var q = SIMD4<Float>.zero
}

/// What the stage is drawn with: fewer samples and no reflections on a Mac that can't keep up.
public struct AlbumStageQuality: Sendable, Equatable {
    public var samples: Int
    public var reflections: Bool

    public init(samples: Int, reflections: Bool) {
        self.samples = samples
        self.reflections = reflections
    }

    /// Best first.
    public static let ladder = [
        AlbumStageQuality(samples: 4, reflections: true), AlbumStageQuality(samples: 2, reflections: true),
        AlbumStageQuality(samples: 1, reflections: true), AlbumStageQuality(samples: 1, reflections: false),
    ]
}

/// Chooses the quality from how long the GPU takes over a frame: down a step when frames run long, back up (at most
/// twice, so it can't see-saw) when they have been quick for a while.
public struct AlbumStagePace: Sendable, Equatable {
    public private(set) var level = 0
    private var average = 0.0
    private var frames = 0
    private var raises = 0
    /// Milliseconds of GPU time a frame may take, and the time under which a better level is tried.
    public static let slow = 10.0
    public static let quick = 3.0

    public init() {}

    public var quality: AlbumStageQuality { AlbumStageQuality.ladder[level] }

    public mutating func note(milliseconds: Double) {
        average = frames == 0 ? milliseconds : average + (milliseconds - average) * 0.15
        frames += 1
        if average > Self.slow, frames >= 12, level < AlbumStageQuality.ladder.count - 1 {
            level += 1
            frames = 0
        } else if average < Self.quick, frames >= 120, level > 0, raises < 2 {
            level -= 1
            raises += 1
            frames = 0
        }
    }
}

@MainActor
public final class AlbumStageRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    public var style = AlbumStageStyle.carousel {
        didSet {
            guard style != oldValue else { return }
            // Each way of showing wants its own of a cover (a spine, a bigger picture): ask again.
            pending.removeAll()
            dirty = true
        }
    }
    public var items: [AlbumStageItem] = [] {
        didSet {
            motion.count = items.count
            dirty = true
        }
    }
    /// The chosen album and how the row moves to it.
    public var motion = AlbumStageMotion() { didSet { if motion != oldValue { dirty = true } } }
    /// Reduce Motion: nothing springs or flies, no record turns.
    public var calm = false { didSet { dirty = true } }
    /// The room's colour (sRGB): the window's own, so the stage is part of the page.
    public var backdrop = SIMD3<Float>(0.07, 0.07, 0.08) { didSet { dirty = true } }
    /// Where the pointer is over the view (-1…1 across and up; zero when it isn't over it).
    public var pointer = SIMD2<Float>.zero { didSet { if pointer != oldValue { dirty = true } } }
    /// The album being played (its record turns while it plays).
    public var playing: String? { didSet { dirty = true } }
    public var isPlaying = false { didSet { dirty = true } }
    /// Asks for an album's cover at a side in pixels, and whether its spine is wanted too; answer with `setCover`.
    public var coverRequest: ((AlbumStageItem, Int, Bool) -> Void)?

    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [Int: MTLRenderPipelineState] = [:]
    private let depthWrite: MTLDepthStencilState
    private let depthNone: MTLDepthStencilState
    private let pixelFormat: MTLPixelFormat = .bgra8Unorm
    private let blank: MTLTexture

    private struct Mesh {
        var vertices: MTLBuffer
        var indices: MTLBuffer
        var count: Int
    }
    private let box: Mesh
    private let disc: Mesh
    private let plane: Mesh

    private struct Entry {
        var cover: AlbumStageCover
        var used = 0
        var shown: Float = 0
        /// The picture key the cover was made for (nil: the album had none then).
        var key: String?
        /// How many times a cover for this key has come without its picture, and the frame of the last one.
        var misses = 0
        var answered = 0
    }
    private var covers: [String: Entry] = [:]
    private struct Pending {
        var side: Int
        var key: String?
        var since: Int
    }
    /// What each cover has been asked for, until it arrives.
    private var pending: [String: Pending] = [:]
    /// A request nobody has answered for this many frames is forgotten (the page that made it may be gone), so a
    /// lost answer can't use up the requests allowed at once for good.
    static let answerFrames = 600
    /// A cover that came without its picture, though the album has one, is asked for again after this many frames, at
    /// most `attempts` times in all.
    static let retryFrames = 120
    static let attempts = 4
    private var waitingToRetry = false
    static let coverLimit = 280
    /// How many covers may be on their way at once.
    static let requestsAtOnce = 8

    private var frame = 0
    private var dirty = true
    private var lastDraw: CFTimeInterval = 0
    private var lean = SIMD2<Float>.zero
    private var glow = SIMD4<Float>.zero
    private var spin: Double = 0
    private var buffers: [MTLBuffer] = []
    private var bufferIndex = 0
    private var colour: MTLTexture?
    private var depth: MTLTexture?
    private var targetKey = SIMD3<Int>(0, 0, 0)
    private var pace = AlbumStagePace()
    private let timings = OSAllocatedUnfairLock(initialState: [Double]())
    /// As last drawn, for clicks.
    private var lastPoses: [AlbumStagePose] = []
    private var lastLayout = AlbumStageLayout(style: .carousel, aspect: 1.6)
    private var lastCamera = AlbumStageCamera(eye: .zero, target: SIMD3(0, 0, -1), fieldOfView: 0.5)

    public var quality: AlbumStageQuality { pace.quality }
    /// Fixes the quality (for pictures made offline); nil lets the frames' times choose.
    public var fixedQuality: AlbumStageQuality?

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            library = try device.makeLibrary(source: AlbumStageShaders.source, options: nil)
        } catch {
            NSLog("Album stage: shaders failed to compile: \(error)")
            return nil
        }
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .less
        d.isDepthWriteEnabled = true
        let none = MTLDepthStencilDescriptor()
        none.depthCompareFunction = .always
        none.isDepthWriteEnabled = false
        guard let depthWrite = device.makeDepthStencilState(descriptor: d),
              let depthNone = device.makeDepthStencilState(descriptor: none),
              let box = Self.makeMesh(device, Self.boxGeometry()), let disc = Self.makeMesh(device, Self.discGeometry()),
              let plane = Self.makeMesh(device, Self.planeGeometry()) else { return nil }
        self.depthWrite = depthWrite
        self.depthNone = depthNone
        self.box = box
        self.disc = disc
        self.plane = plane
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let blank = device.makeTexture(descriptor: t) else { return nil }
        var grey: [UInt8] = [40, 40, 40, 255]
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &grey, bytesPerRow: 4)
        self.blank = blank
        super.init()
        guard pipeline(samples: 1) != nil else { return nil }
    }

    // MARK: Covers

    /// A cover that was asked for has been made ready (`AlbumStageCover.prepare`).
    public func setCover(_ cover: AlbumStageCover, for id: String) {
        let key = pending[id]?.key ?? items.first { $0.id == id }?.artworkKey
        pending[id] = nil
        // A bigger picture of a cover already showing takes its place without fading in again.
        let shown = covers[id].map { $0.cover.hasPicture ? $0.shown : 0 } ?? 0
        var entry = Entry(cover: cover, used: frame, shown: shown, key: key, misses: 0, answered: frame)
        if !cover.hasPicture, key != nil {
            entry.misses = (covers[id].map { $0.key == key ? $0.misses : 0 } ?? 0) + 1
        }
        covers[id] = entry
        dirty = true
    }

    /// Forgets every cover (the library's pictures changed).
    public func resetCovers() {
        covers.removeAll()
        pending.removeAll()
        dirty = true
    }

    /// The chosen album's main colour (sRGB), once its cover is in.
    public func colour(of id: String) -> SIMD3<Float>? { covers[id]?.cover.colour }
    /// Whether an album's cover is in hand with its picture (not just its colours).
    public func hasPicture(of id: String) -> Bool { covers[id]?.cover.hasPicture ?? false }

    // MARK: When to draw

    /// Something is still moving: the view should draw another frame.
    public var needsFrame: Bool {
        if dirty || !motion.isResting || waitingToRetry { return true }
        if simd_length(lean - (calm ? .zero : pointer)) > 0.002 { return true }
        if turning { return true }
        return false
    }

    private var turning: Bool {
        guard !calm, isPlaying, style.medium != .cover, let playing, items.indices.contains(motion.focused) else { return false }
        return items[motion.focused].id == playing && motion.settled > 0
    }

    // MARK: Clicks

    /// The album drawn under `point` (in the view's own points, from its top left).
    public func album(at point: CGPoint, in size: CGSize) -> Int? {
        guard size.width > 0, size.height > 0 else { return nil }
        return lastLayout.hit(SIMD2(Float(point.x / size.width), Float(point.y / size.height)), poses: lastPoses, camera: lastCamera)
    }

    /// How many albums a scroll of `points` moves the row.
    public func travel(points: CGSize, viewHeight: CGFloat) -> Double {
        lastLayout.travel(points: SIMD2(Float(points.width), Float(points.height)), viewHeight: Float(viewHeight))
    }

    // MARK: MTKViewDelegate

    public nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { dirty = true }
    }

    public nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { drawOnMain(in: view) }
    }

    private func drawOnMain(in view: MTKView) {
        guard let drawable = view.currentDrawable else { return }
        let now = CACurrentMediaTime()
        let dt = lastDraw > 0 ? min(0.1, now - lastDraw) : 1.0 / 60
        lastDraw = now
        guard let buffer = encode(into: drawable.texture, dt: dt) else { return }
        buffer.present(drawable)
        buffer.commit()
    }

    /// Forgets when the last frame was drawn (the view stopped drawing for a while): the next one moves on a frame's
    /// worth, not the whole pause.
    public func resumed() { lastDraw = 0 }

    // MARK: Offscreen

    /// Renders one frame offscreen, `width` × `height` pixels, and returns it as BGRA bytes (top row first). With
    /// `settled`, everything is where it comes to rest: covers faded in, the row on its album.
    public func renderOffscreen(width: Int, height: Int, dt: Double = 1.0 / 60, settled: Bool = false) -> [UInt8]? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let target = device.makeTexture(descriptor: d) else { return nil }
        if settled {
            motion.go(to: motion.focused, animated: false)
            for key in covers.keys { covers[key]?.shown = 1 }
            lean = calm ? .zero : pointer
            glow.w = -1
        }
        guard let buffer = encode(into: target, dt: dt) else { return nil }
        if target.storageMode == .managed, let blit = buffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    // MARK: Frame

    private struct Draw {
        var mesh: Int               // 0 box, 1 disc, 2 plane
        var uniforms: AlbumStageDrawUniforms
        var art: MTLTexture?
        var spine: MTLTexture?
        var record: VinylUniforms?
        var depth = true
    }

    private func encode(into target: MTLTexture, dt: Double) -> MTLCommandBuffer? {
        frame += 1
        dirty = false
        for ms in timings.withLock({ t in let all = t; t.removeAll(); return all }) { pace.note(milliseconds: ms) }
        let quality = fixedQuality ?? pace.quality
        let samples = device.supportsTextureSampleCount(quality.samples) ? quality.samples : 1
        let width = target.width, height = target.height
        guard width > 0, height > 0, let pipeline = pipeline(samples: samples) else { return nil }

        // Motion.
        if calm, motion.target != nil { motion.go(to: motion.focused, animated: false) }
        motion.advance(by: dt)
        let aim = calm ? SIMD2<Float>.zero : pointer
        lean += (aim - lean) * Float(1 - exp(-dt / 0.18))
        if turning { spin += dt * (style.medium == .record ? 33.333 / 60 * 2 * .pi : 2.4) }

        let layout = AlbumStageLayout(style: style, aspect: Float(width) / Float(height), calm: calm)
        let camera = layout.camera(position: motion.position, count: items.count, pointer: lean)
        let range = layout.visible(around: motion.position, count: items.count)
        let settled = Float(motion.settled)
        let poses = range.map {
            layout.pose(index: $0, position: motion.position, count: items.count, settled: settled, seed: items[$0].seed)
        }
        lastPoses = poses
        lastLayout = layout
        lastCamera = camera
        requestCovers(range: range, layout: layout, pixelHeight: height)

        // The room takes a little of the chosen cover's colour.
        let focused = items.indices.contains(motion.focused) ? covers[items[motion.focused].id]?.cover.colour : nil
        let wanted = SIMD4(focused ?? backdrop, focused == nil ? 0 : 0.09)
        if glow.w < 0 { glow = wanted } else { glow += (wanted - glow) * Float(1 - exp(-dt / 0.35)) }
        if simd_length(wanted - glow) > 0.004 { dirty = true }

        var frameUniforms = AlbumStageFrameUniforms()
        frameUniforms.viewProjection = camera.viewProjection(aspect: layout.aspect)
        frameUniforms.eye = SIMD4(camera.eye, Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 3600)))
        frameUniforms.view = SIMD4(Float(width), Float(height), camera.target.x, 0)
        let light = Self.luminance(backdrop) > 0.5
        frameUniforms.backdrop = SIMD4(backdrop, quality.reflections ? (light ? 0.22 : 0.36) : 0)
        frameUniforms.glow = glow

        let draws = scene(layout: layout, poses: poses, reflections: quality.reflections, dt: dt)

        // Uniforms for every draw, in one buffer.
        let stride = MemoryLayout<AlbumStageDrawUniforms>.stride
        let recordStride = MemoryLayout<VinylUniforms>.stride
        let records = draws.compactMap(\.record)
        let recordsAt = draws.count * stride
        let length = recordsAt + (records.count + 1) * recordStride
        guard let uniforms = uniformBuffer(length: length) else { return nil }
        let raw = uniforms.contents()
        for (i, draw) in draws.enumerated() {
            raw.advanced(by: i * stride).storeBytes(of: draw.uniforms, as: AlbumStageDrawUniforms.self)
        }
        // The first record is nobody's: every draw has one bound.
        raw.advanced(by: recordsAt).storeBytes(of: Self.record(seed: 0.5, angle: 0), as: VinylUniforms.self)
        for (i, record) in records.enumerated() {
            raw.advanced(by: recordsAt + (i + 1) * recordStride).storeBytes(of: record, as: VinylUniforms.self)
        }

        guard let buffer = queue.makeCommandBuffer(), let pass = passDescriptor(target: target, samples: samples),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<AlbumStageFrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<AlbumStageFrameUniforms>.stride, index: 1)
        encoder.setVertexBuffer(uniforms, offset: 0, index: 2)
        encoder.setFragmentBuffer(uniforms, offset: 0, index: 2)
        encoder.setFragmentBuffer(uniforms, offset: recordsAt, index: 3)
        var depthOn: Bool?
        var mesh = -1
        var recordIndex = 0
        var indexCount = 0
        var indices: MTLBuffer?
        for (i, draw) in draws.enumerated() {
            if depthOn != draw.depth {
                encoder.setDepthStencilState(draw.depth ? depthWrite : depthNone)
                depthOn = draw.depth
            }
            if mesh != draw.mesh {
                let m = draw.mesh == 0 ? box : draw.mesh == 1 ? disc : plane
                encoder.setVertexBuffer(m.vertices, offset: 0, index: 0)
                indices = m.indices
                indexCount = m.count
                mesh = draw.mesh
            }
            encoder.setVertexBufferOffset(i * stride, index: 2)
            encoder.setFragmentBufferOffset(i * stride, index: 2)
            if draw.record != nil {
                recordIndex += 1
                encoder.setFragmentBufferOffset(recordsAt + recordIndex * recordStride, index: 3)
            }
            encoder.setFragmentTexture(draw.art ?? blank, index: 0)
            encoder.setFragmentTexture(draw.spine ?? blank, index: 1)
            if let indices {
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indices,
                                              indexBufferOffset: 0)
            }
        }
        encoder.endEncoding()
        let timings = self.timings
        buffer.addCompletedHandler { b in
            let t = b.gpuEndTime - b.gpuStartTime
            if t > 0, t < 1 { timings.withLock { $0.append(t * 1000) } }
        }
        evictCovers(keeping: range)
        return buffer
    }

    // MARK: The scene

    static func luminance(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) }

    /// A record of the album's own: a side of a few songs, dust and hairlines to its number.
    static func record(seed: Float, angle: Double) -> VinylUniforms {
        let songs = 4 + Int(seed * 97) % 4
        let durations = (0..<songs).map { 150.0 + Double((Int(seed * 7919) + $0 * 37) % 140) }
        let side = VinylSide(durations: durations, current: 0, seed: UInt32(seed * 9973))
        return VinylUniforms(angle: angle, side: side, hasArt: true, arm: .standard, yaw: 0, lift: 0, armShown: false)
    }

    private func scene(layout: AlbumStageLayout, poses: [AlbumStagePose], reflections: Bool, dt: Double) -> [Draw] {
        var behind: [Draw] = [], mirrored: [Draw] = [], shadows: [Draw] = [], solid: [Draw] = []
        let medium = style.medium
        let size = medium.size
        let floor = style != .shelf

        var backdropDraw = AlbumStageDrawUniforms()
        backdropDraw.size = SIMD4(1, 1, 1, 7)
        behind.append(Draw(mesh: 2, uniforms: backdropDraw, depth: false))
        if floor {
            var u = AlbumStageDrawUniforms()
            u.model = .translation(SIMD3(0, 0, -6)) * .scale(SIMD3(60, 1, 40))
            u.size = SIMD4(60, 1, 40, 4)
            u.p = SIMD4(1, 0, 0, 0)
            behind.append(Draw(mesh: 2, uniforms: u, depth: false))
        }

        func place(_ u: inout AlbumStageDrawUniforms, _ m: simd_float4x4, centre: SIMD3<Float>, size: SIMD3<Float>) {
            u.model = m * .translation(centre) * .scale(size)
            u.ax = m.columns.0
            u.ay = m.columns.1
            u.az = m.columns.2
            u.size = SIMD4(size, u.size.w)
        }

        for pose in poses {
            let item = items[pose.index]
            let seed = item.seed
            var entry = covers[item.id]
            if entry != nil {
                entry!.used = frame
                if entry!.shown < 1 {
                    entry!.shown = min(entry!.shown + Float(dt / 0.3), 1)
                    dirty = true
                }
                covers[item.id] = entry
            }
            let cover = entry?.cover
            let fallback = AlbumStageCover.colours(seed: seed)
            let tint = Self.linear(cover?.colour ?? fallback.colour), tint2 = Self.linear(cover?.accent ?? fallback.accent)
            let artIn: Float = cover?.art != nil ? (entry?.shown ?? 0) : 0
            let isPlaying = item.id == playing
            let angle = isPlaying ? Float(spin.truncatingRemainder(dividingBy: 2 * .pi)) : seed * 6.283
            let m = pose.matrix

            var album = AlbumStageDrawUniforms()
            album.size.w = medium == .compactDisc ? 1 : 0
            place(&album, m, centre: SIMD3(0, size.y / 2, 0), size: size)
            album.p = SIMD4(pose.focus, pose.dim, seed, angle)
            album.tint = SIMD4(tint, artIn)
            album.tint2 = SIMD4(tint2, cover?.spine != nil ? 1 : 0)
            album.q = SIMD4(0, medium == .record ? 1 : 0, 0, 0)
            var draws = [Draw(mesh: 0, uniforms: album, art: cover?.art, spine: cover?.spine)]

            // The disc inside, as far out as it is.
            if medium != .cover, pose.slide > 0.01 || medium == .record {
                let r = medium.discRadius
                var u = album
                u.size.w = medium == .record ? 3 : 2
                let home = SIMD3<Float>(medium == .compactDisc ? 0.054 : 0, size.y / 2, 0)
                let out = SIMD3(pose.slideDirection.x, pose.slideDirection.y, 0) * (pose.slide * 2 * r)
                place(&u, m, centre: home + out, size: SIMD3(2 * r, 2 * r, 1))
                draws.append(Draw(mesh: 1, uniforms: u, art: cover?.art,
                                  record: medium == .record ? Self.record(seed: seed, angle: Double(angle)) : nil))
            }
            solid.append(contentsOf: draws)

            if floor, style.isRow {
                if reflections {
                    for var d in draws {
                        d.uniforms.q.x = 1
                        mirrored.append(d)
                    }
                }
                var s = AlbumStageDrawUniforms()
                let ground = simd_float4x4.translation(SIMD3(pose.position.x, 0.0015, pose.position.z)) * .rotationY(pose.yaw)
                place(&s, ground, centre: .zero, size: SIMD3(size.x + 1.0, 1, size.z + 1.0))
                s.size.w = 5
                s.p = SIMD4(1, pose.dim, 0, 0)
                s.q = SIMD4(0, 0, size.x / 2, size.z / 2)
                shadows.append(Draw(mesh: 2, uniforms: s, depth: false))
            }
        }

        solid.append(contentsOf: furniture(layout: layout))
        if style == .crate {
            var s = AlbumStageDrawUniforms()
            place(&s, .translation(SIMD3(0, 0.0015, -0.25)), centre: .zero, size: SIMD3(2.6, 1, 4.6))
            s.size.w = 5
            s.p = SIMD4(0.9, 0, 0, 0)
            s.q = SIMD4(0, 0, 0.62, 1.55)
            shadows.append(Draw(mesh: 2, uniforms: s, depth: false))
        }
        return behind + mirrored + shadows + solid
    }

    /// The shelves of the bookcase, or the crate.
    private func furniture(layout: AlbumStageLayout) -> [Draw] {
        var out: [Draw] = []
        func wood(centre: SIMD3<Float>, size: SIMD3<Float>, light: Float = 1, seed: Float = 0,
                  tint: SIMD3<Float> = SIMD3(0.150, 0.078, 0.040), tint2: SIMD3<Float> = SIMD3(0.060, 0.030, 0.016)) {
            var u = AlbumStageDrawUniforms()
            u.model = .translation(centre) * .scale(size)
            u.size = SIMD4(size, 6)
            u.p = SIMD4(0, 0, seed, 0)
            u.tint = SIMD4(tint, 0)
            u.tint2 = SIMD4(tint2, 0)
            u.q = SIMD4(0, light, 0, 0)
            out.append(Draw(mesh: 0, uniforms: u))
        }
        switch style {
        case .shelf:
            let span = layout.shelfSpan
            let width = span.upperBound - span.lowerBound + 0.10
            let middle = (span.upperBound + span.lowerBound) / 2
            let pitch = AlbumStageLayout.shelfPitch, t = AlbumStageLayout.boardThickness, deep = AlbumStageLayout.shelfDepth
            let at = Int((layout.shelfRow(position: motion.position, count: items.count) + 0.5).rounded(.down))
            // Empty shelves carry on under the last cases, so the bookcase fills the view.
            let first = max(at - 3, 0), last = at + 3
            // A board under each shelf of cases, and one over the top shelf.
            for row in (first - 1)...last where row >= -1 {
                wood(centre: SIMD3(middle, -Float(row) * pitch - t / 2 + (row < 0 ? 0 : 0), -deep / 2 + 0.06),
                     size: SIMD3(width, t, deep), seed: Float(row & 7) * 0.13 + 0.2)
            }
            let top = -Float(first - 1) * pitch, bottom = -Float(last) * pitch - t
            let tall = top - bottom
            for (x, seed) in [(span.lowerBound - 0.05 - 0.03, Float(0.4)), (span.upperBound + 0.05 + 0.03, Float(0.7))] {
                wood(centre: SIMD3(x, (top + bottom) / 2, -deep / 2 + 0.06), size: SIMD3(0.06, tall, deep), seed: seed)
            }
            // Its back, in the shade.
            wood(centre: SIMD3(middle, (top + bottom) / 2, -deep + 0.045), size: SIMD3(width, tall, 0.03), light: 0.45, seed: 0.9)
        case .crate:
            let wall: Float = 0.036, half: Float = 0.555
            let back: Float = -1.75, front: Float = 1.50
            let length = front - back
            let mid = (front + back) / 2
            wood(centre: SIMD3(-half - wall / 2, 0.30, mid), size: SIMD3(wall, 0.60, length + 2 * wall), seed: 0.21,
                 tint: SIMD3(0.30, 0.19, 0.105), tint2: SIMD3(0.16, 0.095, 0.050))
            wood(centre: SIMD3(half + wall / 2, 0.30, mid), size: SIMD3(wall, 0.60, length + 2 * wall), seed: 0.47,
                 tint: SIMD3(0.30, 0.19, 0.105), tint2: SIMD3(0.16, 0.095, 0.050))
            wood(centre: SIMD3(0, 0.22, front + wall / 2), size: SIMD3(2 * half, 0.44, wall), seed: 0.63,
                 tint: SIMD3(0.30, 0.19, 0.105), tint2: SIMD3(0.16, 0.095, 0.050))
            wood(centre: SIMD3(0, 0.30, back - wall / 2), size: SIMD3(2 * half, 0.60, wall), light: 0.6, seed: 0.81,
                 tint: SIMD3(0.30, 0.19, 0.105), tint2: SIMD3(0.16, 0.095, 0.050))
            wood(centre: SIMD3(0, -0.012, mid), size: SIMD3(2 * half, 0.024, length), light: 0.5, seed: 0.33,
                 tint: SIMD3(0.24, 0.15, 0.085), tint2: SIMD3(0.13, 0.08, 0.04))
        default:
            break
        }
        return out
    }

    // MARK: Covers in and out

    private func requestCovers(range: Range<Int>, layout: AlbumStageLayout, pixelHeight: Int) {
        guard let coverRequest, !range.isEmpty else { return }
        // The chosen cover is about half the picture's height; the others are smaller and turned away.
        let front = min(max((pixelHeight * 6 / 10 + 255) / 256 * 256, 512), 1280)
        let others = style == .shelf ? 128 : style == .crate ? 384 : front >= 1024 ? 512 : 384
        let wantsSpine = style == .shelf
        let focus = motion.focused
        for (id, request) in pending where frame - request.since > Self.answerFrames { pending[id] = nil }
        waitingToRetry = false
        // Nearest the chosen album first.
        let order = range.sorted { abs($0 - focus) < abs($1 - focus) }
        for index in order {
            // A few at a time: by the time more could be made ready, the row may have moved on to other albums.
            guard pending.count < Self.requestsAtOnce else { return }
            let item = items[index]
            let near = abs(index - focus) <= 1
            let want = near ? front : others
            let entry = covers[item.id]
            // The album's picture is not the one the cover was made for (it had none then, or it was changed).
            let keyChanged = entry.map { $0.key != item.artworkKey } ?? false
            // The album has a picture but the cover came without it: the file may not have been there yet.
            let missed = item.artworkKey != nil && !keyChanged && entry.map { !$0.cover.hasPicture && $0.misses > 0 && $0.misses < Self.attempts } ?? false
            let due = missed && entry.map { frame - $0.answered >= Self.retryFrames } ?? false
            if missed && !due { waitingToRetry = true }
            let have = entry.map { $0.cover.hasPicture ? $0.cover.side : want } ?? 0
            let spineMissing = wantsSpine && entry != nil && entry?.cover.spine == nil
            let wanted = have < want || spineMissing || (keyChanged && item.artworkKey != nil) || due
            guard wanted, pending[item.id] == nil else { continue }
            // While the row flies past, only the small pictures are worth fetching.
            if near && have > 0 && motion.settled < 0.5 && !spineMissing && !due { continue }
            pending[item.id] = Pending(side: want, key: item.artworkKey, since: frame)
            coverRequest(item, want, wantsSpine)
        }
    }

    private func evictCovers(keeping range: Range<Int>) {
        guard covers.count > Self.coverLimit else { return }
        let keep = Set(range.map { items[$0].id })
        let old = covers.filter { !keep.contains($0.key) }.sorted { $0.value.used < $1.value.used }
        for (key, _) in old.prefix(covers.count - Self.coverLimit * 3 / 4) { covers[key] = nil }
    }

    // MARK: Metal

    private func pipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = pipelines[samples] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "as_vertex")
        d.fragmentFunction = library.makeFunction(name: "as_fragment")
        let v = MTLVertexDescriptor()
        v.attributes[0].format = .float3
        v.attributes[0].offset = 0
        v.attributes[1].format = .float3
        v.attributes[1].offset = 12
        v.attributes[2].format = .float2
        v.attributes[2].offset = 24
        v.layouts[0].stride = 32
        d.vertexDescriptor = v
        d.rasterSampleCount = samples
        d.colorAttachments[0].pixelFormat = pixelFormat
        d.colorAttachments[0].isBlendingEnabled = true
        d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        d.colorAttachments[0].sourceAlphaBlendFactor = .one
        d.colorAttachments[0].destinationAlphaBlendFactor = .one
        d.depthAttachmentPixelFormat = .depth32Float
        do {
            let p = try device.makeRenderPipelineState(descriptor: d)
            pipelines[samples] = p
            return p
        } catch {
            NSLog("Album stage: pipeline failed: \(error)")
            return nil
        }
    }

    private func passDescriptor(target: MTLTexture, samples: Int) -> MTLRenderPassDescriptor? {
        let key = SIMD3(target.width, target.height, samples)
        if key != targetKey || depth == nil {
            let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: target.width, height: target.height,
                                                              mipmapped: false)
            dd.usage = .renderTarget
            dd.storageMode = .private
            dd.textureType = samples > 1 ? .type2DMultisample : .type2D
            dd.sampleCount = samples
            depth = device.makeTexture(descriptor: dd)
            if samples > 1 {
                let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: target.width, height: target.height,
                                                                  mipmapped: false)
                cd.usage = .renderTarget
                cd.storageMode = .private
                cd.textureType = .type2DMultisample
                cd.sampleCount = samples
                colour = device.makeTexture(descriptor: cd)
            } else {
                colour = nil
            }
            targetKey = key
        }
        guard let depth else { return nil }
        let pass = MTLRenderPassDescriptor()
        if samples > 1 {
            guard let colour else { return nil }
            pass.colorAttachments[0].texture = colour
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(backdrop.x), green: Double(backdrop.y), blue: Double(backdrop.z), alpha: 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }

    /// A buffer for this frame's uniforms: one of a few taken in turn (the GPU may still be reading the last ones).
    private func uniformBuffer(length: Int) -> MTLBuffer? {
        if buffers.count < 4 {
            guard let b = device.makeBuffer(length: max(length, 64 * 1024), options: .storageModeShared) else { return nil }
            buffers.append(b)
            bufferIndex = buffers.count - 1
            return b
        }
        bufferIndex = (bufferIndex + 1) % buffers.count
        if buffers[bufferIndex].length < length {
            guard let b = device.makeBuffer(length: length * 2, options: .storageModeShared) else { return nil }
            buffers[bufferIndex] = b
        }
        return buffers[bufferIndex]
    }

    // MARK: Meshes

    struct Geometry {
        var vertices: [Float] = []      // position, normal, uv: 8 floats each
        var indices: [UInt16] = []
    }

    private static func makeMesh(_ device: MTLDevice, _ g: Geometry) -> Mesh? {
        guard let v = device.makeBuffer(bytes: g.vertices, length: g.vertices.count * 4, options: .storageModeShared),
              let i = device.makeBuffer(bytes: g.indices, length: g.indices.count * 2, options: .storageModeShared) else { return nil }
        return Mesh(vertices: v, indices: i, count: g.indices.count)
    }

    /// A box of side 1 about the origin: four corners to a face, each with the face's own normal.
    static func boxGeometry() -> Geometry {
        var g = Geometry()
        for axis in 0..<3 {
            for sign in [Float(1), -1] {
                var n = SIMD3<Float>.zero, u = SIMD3<Float>.zero, v = SIMD3<Float>.zero
                n[axis] = sign
                u[(axis + 1) % 3] = 1
                v[(axis + 2) % 3] = 1
                let base = UInt16(g.vertices.count / 8)
                for (a, b) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
                    let p = n * 0.5 + u * (a * 0.5) + v * (b * 0.5)
                    g.vertices += [p.x, p.y, p.z, n.x, n.y, n.z, a * 0.5 + 0.5, b * 0.5 + 0.5]
                }
                g.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return g
    }

    /// A disc of diameter 1 in the xy plane, facing +z.
    static func discGeometry(segments: Int = 128) -> Geometry {
        var g = Geometry()
        g.vertices += [0, 0, 0, 0, 0, 1, 0.5, 0.5]
        for i in 0..<segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            let x = cos(a) * 0.5, y = sin(a) * 0.5
            g.vertices += [x, y, 0, 0, 0, 1, x + 0.5, 0.5 - y]
        }
        for i in 0..<segments {
            g.indices += [0, UInt16(1 + i), UInt16(1 + (i + 1) % segments)]
        }
        return g
    }

    /// A square of side 1 in the xz plane, facing up.
    static func planeGeometry() -> Geometry {
        var g = Geometry()
        for (x, z) in [(Float(-0.5), Float(-0.5)), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
            g.vertices += [x, 0, z, 0, 1, 0, x + 0.5, z + 0.5]
        }
        g.indices = [0, 1, 2, 0, 2, 3]
        return g
    }
}
