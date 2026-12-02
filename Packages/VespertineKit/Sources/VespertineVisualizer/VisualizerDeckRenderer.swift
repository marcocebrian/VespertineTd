//
// Vespertine: the Vinyl style's turntables in 3D (VisualizerDeckShaders). The deck is marched into a few textures only
// when the camera, the model or the window changes: while the camera moves, roughly at half size each frame; once it
// stops, at the window's own size with four rays a pixel (so its edges are smooth on any display), a band of rows a
// frame, as many as the GPU draws in a few milliseconds, until it's whole. The tonearm's shadow on it is drawn again
// only when the arm moves; each frame then lights the record, the lights and the cover and draws the arm over it.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Metal
import os
import simd

/// Mirrors `VdU` (VisualizerDeckShaders).
struct VinylDeckUniforms {
    var cam0 = SIMD4<Float>.zero    // position, tan(fov / 2)
    var cam1 = SIMD4<Float>.zero    // forward
    var cam2 = SIMD4<Float>.zero    // right
    var cam3 = SIMD4<Float>.zero    // up
    var deck0 = SIMD4<Float>.zero   // model, record height, plinth height, plinth edge
    var deck1 = SIMD4<Float>.zero   // plinth min, max
    var deck2 = SIMD4<Float>.zero   // platter radius, bottom, top, feet
    var deck3 = SIMD4<Float>.zero   // mat radius, thickness, pivot
    var view0 = SIMD4<Float>.zero   // kept picture's width, height, its pixels per window pixel, view
    var view1 = SIMD4<Float>.zero   // strobe lamp, sleeve shown, arm's shadow kept, unused
    var view2 = SIMD4<Float>.zero   // the cover's stand 0…1, rays per kept pixel, unused, unused

    init(camera: VinylCamera, deck: TurntableDeck, view: VisualizerVinylView, stand: Double = 0) {
        let b = camera.basis
        func f(_ v: SIMD3<Double>, _ w: Double = 0) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(w)) }
        cam0 = f(b.position, b.tanHalf)
        cam1 = f(b.forward)
        cam2 = f(b.right)
        cam3 = f(b.up)
        deck0 = SIMD4(Float(deck.model), Float(deck.recordHeight), Float(deck.plinthHeight), Float(deck.edge))
        deck1 = SIMD4(Float(deck.plinthMin.x), Float(deck.plinthMin.y), Float(deck.plinthMax.x), Float(deck.plinthMax.y))
        deck2 = SIMD4(Float(deck.platterRadius), Float(deck.platterBottom), Float(deck.platterTop), Float(deck.feet))
        deck3 = SIMD4(Float(deck.matRadius), Float(deck.matThickness), Float(deck.pivot.x), Float(deck.pivot.y))
        view0.w = Float(VisualizerVinylView.allCases.firstIndex(of: view) ?? 0)
        view1.y = view == .top ? 1 : 0
        view2.x = Float(stand)
        view2.y = 1
    }
}

/// Where the Vinyl style's camera is and where it's going (a glide between views), and the stylus it follows.
struct VinylCameraMotion {
    static let glideSeconds = 1.3
    /// The stylus view moves on only when the stylus has drifted this far from where it looks (record units: 2 mm).
    static let stylusDrift = 2 * VinylGeometry.unitsPerMM

    private(set) var camera: VinylCamera?
    /// The view it's at, or gliding to.
    private(set) var view: VisualizerVinylView?
    private var from: VinylCamera?
    private var glide = 1.0
    /// Whether it's done gliding.
    var arrived: Bool { glide >= 1 }
    private var anchor: SIMD3<Double>?
    private var anchorGoal: SIMD3<Double>?

    /// One frame on: the camera for `view` of `deck`, gliding there from where it was if the view changed.
    /// `flatTop`: where the flat top-down picture puts the spindle, and its scale, when that's what's drawn from above
    /// (so a glide away from it starts where it was).
    mutating func step(view: VisualizerVinylView, deck: TurntableDeck, size: CGSize, stylus: SIMD3<Double>,
                       sleeve: Double, place: Double, titleRoom: Double, flatTop: (CGPoint, Double)? = nil,
                       stand: Double = 0, dt: Double, calm: Bool) -> VinylCamera {
        if anchorGoal.map({ simd_length($0 - stylus) > Self.stylusDrift }) ?? true { anchorGoal = stylus }
        let goal3 = anchorGoal ?? stylus
        if let a = anchor, !calm {
            let k = 1 - exp(-dt / 0.35)
            let next = a + (goal3 - a) * k
            anchor = simd_length(goal3 - next) < 0.02 * VinylGeometry.unitsPerMM ? goal3 : next
        } else {
            anchor = goal3
        }
        let target = view == .top && flatTop != nil
            ? VinylCamera.top(centre: flatTop!.0, unit: flatTop!.1, size: size)
            : VinylCamera.view(view, deck: deck, size: size, stylus: anchor ?? stylus, sleeve: sleeve, place: place,
                               titleRoom: titleRoom, stand: stand)
        if self.view != view {
            from = self.view == nil || calm ? nil : camera
            glide = from == nil ? 1 : 0
            self.view = view
        }
        if glide < 1, let from {
            glide = min(1, glide + dt / Self.glideSeconds)
            let e = glide * glide * (3 - 2 * glide)
            camera = VinylCamera.between(from, target, e)
        } else {
            camera = target
        }
        return camera ?? target
    }
}

/// How fast the GPU marches the deck, learnt from the frames it draws: what a frame costs without any of the kept
/// picture, and what each ray of it adds. Sets how many rows of it a frame draws, and how many rays a pixel.
struct VinylTracePace: Sendable {
    /// The time a frame may spend on the kept picture, beyond its own (milliseconds).
    static let budget = 4.0
    /// The longest the whole kept picture should take to draw (milliseconds): beyond it, fewer rays a pixel.
    static let longest = 2500.0
    private(set) var frame = 0.0
    private var hasFrame = false
    /// Milliseconds a ray (a first guess, for an M1's GPU; it's measured from then on).
    private(set) var perRay = 2.5e-5

    /// A frame drawn in `ms` that marched `rays` rays of the kept picture.
    mutating func record(ms: Double, rays: Int) {
        guard ms.isFinite, ms > 0, ms < 1000 else { return }
        if rays == 0 {
            frame = hasFrame ? frame * 0.9 + ms * 0.1 : ms
            hasFrame = true
        } else if hasFrame {
            let each = max(ms - frame, 0) / Double(rays)
            perRay = min(max(perRay * 0.6 + each * 0.4, 1e-7), 1e-2)
        }
    }

    /// Rays a frame may march.
    var raysPerFrame: Int { Int(min(max(Self.budget / perRay, 20_000), 60_000_000)) }

    /// Rays a pixel for a kept picture of `pixels`: four, unless drawing it all would take too long.
    func raysPerPixel(pixels: Int) -> Int {
        for n in [4, 2] where Double(pixels * n) * perRay <= Self.longest { return n }
        return 1
    }
}

/// The 3D turntables' passes and what they keep between frames.
@MainActor
final class VinylDeckRenderer {
    /// The most pixels the kept picture may have on a Mac with plenty of memory for the GPU (a 5K display's full
    /// screen); with less, fewer (`pixelCap`). More than its cap, and it's drawn smaller and smoothly stretched.
    nonisolated static let maxKeptPixels = 16_600_000.0

    /// The kept picture's cap for a GPU: by the memory it may use (each kept pixel takes 24 bytes, and a preview).
    nonisolated static func pixelCap(workingSet bytes: UInt64) -> Double {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 20 ? maxKeptPixels : gb >= 10 ? 8_500_000 : gb >= 5 ? 5_000_000 : 2_400_000
    }

    let scenePipeline: MTLRenderPipelineState
    private let device: MTLDevice
    private let tracePipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let cap: Double
    /// The kept picture: drawn whole at about half size while the camera moves, and at full size in bands once it
    /// stops; whichever is whole for the camera as it is now is shown.
    private var preview: Kept?
    private var full: Kept?
    private var shadow: MTLTexture?
    private var shadowed: ShadowKey?
    private var lastCamera: VinylCamera?
    var motion = VinylCameraMotion()
    /// The cover's stand beside the deck in the angled views: 0 away, 1 in place (it slides in and out).
    private(set) var stand = 0.0
    /// The camera as last drawn (for clicks).
    private(set) var camera: VinylCamera?
    /// The deck as last drawn (for clicks on the cover's stand).
    private(set) var deck: TurntableDeck?
    private let pace = OSAllocatedUnfairLock(initialState: VinylTracePace())

    private struct TraceKey: Equatable {
        var camera: VinylCamera
        var deck: TurntableDeck
        var stand: Double
        var size: SIMD2<Int>
    }

    /// One kept picture: its textures (see `VdGBuffer`), what it was drawn for, and how much of it is drawn.
    private final class Kept {
        let size: SIMD2<Int>
        let colour: MTLTexture
        let depth: MTLTexture
        let normal: MTLTexture
        let aux: MTLTexture
        var key: TraceKey?
        var rows = 0
        var rays = 1

        init?(device: MTLDevice, size: SIMD2<Int>) {
            func make(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                return device.makeTexture(descriptor: d)
            }
            guard let c = make(.rgba16Float), let z = make(.r32Float), let n = make(.rgba16Float), let a = make(.rgba8Unorm)
            else { return nil }
            self.size = size
            colour = c; depth = z; normal = n; aux = a
        }

        func whole(for key: TraceKey) -> Bool { self.key == key && rows >= size.y }
    }

    private struct ShadowKey: Equatable {
        var trace: TraceKey
        var full: Bool
        var arm: TonearmGeometry
        var yaw: Double
        var lift: Double

        func stillGood(for now: ShadowKey) -> Bool {
            trace == now.trace && full == now.full && arm == now.arm && abs(yaw - now.yaw) < 0.002 && abs(lift - now.lift) < 0.5
        }
    }

    init?(device: MTLDevice, library: MTLLibrary, vertex: MTLFunction, pixelFormat: MTLPixelFormat) {
        guard let trace = library.makeFunction(name: "vz_deck_trace"), let scene = library.makeFunction(name: "vz_vinyl_deck"),
              let shadow = library.makeFunction(name: "vz_deck_shadow") else { return nil }
        let t = MTLRenderPipelineDescriptor()
        t.vertexFunction = vertex
        t.fragmentFunction = trace
        t.colorAttachments[0].pixelFormat = .rgba16Float
        t.colorAttachments[1].pixelFormat = .r32Float
        t.colorAttachments[2].pixelFormat = .rgba16Float
        t.colorAttachments[3].pixelFormat = .rgba8Unorm
        let s = MTLRenderPipelineDescriptor()
        s.vertexFunction = vertex
        s.fragmentFunction = scene
        s.colorAttachments[0].pixelFormat = pixelFormat
        let h = MTLRenderPipelineDescriptor()
        h.vertexFunction = vertex
        h.fragmentFunction = shadow
        h.colorAttachments[0].pixelFormat = .r8Unorm
        guard let tp = try? device.makeRenderPipelineState(descriptor: t), let sp = try? device.makeRenderPipelineState(descriptor: s),
              let hp = try? device.makeRenderPipelineState(descriptor: h) else { return nil }
        self.device = device
        tracePipeline = tp
        scenePipeline = sp
        shadowPipeline = hp
        cap = Self.pixelCap(workingSet: device.recommendedMaxWorkingSetSize)
    }

    /// The kept picture's size for a window of `size` pixels: the window's own, up to `cap` pixels.
    nonisolated static func keptSize(for size: CGSize, cap: Double = maxKeptPixels) -> SIMD2<Int> {
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1)
        let k = min(1, (cap / (w * h)).squareRoot())
        return SIMD2(max(Int(w * k), 1), max(Int(h * k), 1))
    }

    /// Follows the camera while the flat top-down picture is drawn instead (so a change of view glides from it).
    func follow(size: CGSize, settings: VisualizerSettings, flatTop: (CGPoint, Double), dt: Double, calm: Bool) {
        stand = 0
        let cam = motion.step(view: .top, deck: settings.turntable.deck, size: size, stylus: .zero, sleeve: 0, place: 0,
                              titleRoom: 0, flatTop: flatTop, dt: dt, calm: calm)
        lastCamera = cam
        camera = cam
    }

    /// Whether the cover is on its stand where a click lands (a point in the window, y down, in a window of `size`,
    /// both in the same units).
    func standHit(at point: CGPoint, in size: CGSize) -> Bool {
        guard stand > 0.5, let camera, let deck, let ray = camera.ray(at: point, in: size) else { return false }
        let origin = ray.origin + SIMD3(0, 0, deck.recordHeight)
        return deck.coverStand(stand).facePoint(origin: origin, direction: ray.direction) != nil
    }

    /// Readies this frame: the camera, and the deck and the arm's shadow drawn again if they must be. Returns the
    /// uniforms for `vz_vinyl_deck`, or nil if the textures couldn't be made (the caller falls back to the top view).
    func prepare(buffer: MTLCommandBuffer, size: CGSize, settings: VisualizerSettings, cover: VisualizerCoverPose,
                 titleRoom: Double, flatTop: (CGPoint, Double)?, vinyl: VinylUniforms, arm: TonearmGeometry, yaw: Double,
                 lift: Double, platterSpeed: Double, dt: Double, calm: Bool) -> VinylDeckUniforms? {
        let deck = settings.turntable.deck
        let fullSize = Self.keptSize(for: size, cap: cap)
        let previewSize = SIMD2(max(fullSize.x / 2, 1), max(fullSize.y / 2, 1))
        guard ensure(full: fullSize, preview: previewSize), let preview, let full else { return nil }
        // The cover's stand comes in (from the left) in the angled views when the cover is on its sleeve.
        let wantStand = settings.vinylView != .top && settings.vinylView != .stylus && settings.vinylCover != .label ? 1.0 : 0.0
        if calm || !dt.isFinite {
            stand = wantStand
        } else {
            let step = dt / 0.9
            stand = wantStand > stand ? min(wantStand, stand + step) : max(wantStand, stand - step)
        }
        let standEased = stand * stand * (3 - 2 * stand)
        let tip = arm.stylus(yaw: yaw)
        let cam = motion.step(view: settings.vinylView, deck: deck, size: size,
                              stylus: SIMD3(tip.x, tip.y, lift * VinylGeometry.unitsPerMM),
                              sleeve: cover.layout, place: cover.place, titleRoom: titleRoom, flatTop: flatTop,
                              stand: standEased, dt: dt, calm: calm)
        let moving = lastCamera.map { $0 != cam } ?? false
        lastCamera = cam
        camera = cam
        self.deck = deck
        let key = TraceKey(camera: cam, deck: deck, stand: standEased, size: SIMD2(Int(size.width), Int(size.height)))
        func uniforms(for kept: Kept) -> VinylDeckUniforms {
            var w = VinylDeckUniforms(camera: cam, deck: deck, view: settings.vinylView, stand: standEased)
            w.view0.x = Float(kept.size.x)
            w.view0.y = Float(kept.size.y)
            w.view0.z = Float(Double(kept.size.x) / max(Double(size.width), 1))
            w.view1.x = settings.turntable == .studio ? Float(min(max(platterSpeed, 0), 1)) : 0
            w.view2.y = Float(kept.rays)
            return w
        }

        // While the camera moves, the preview each frame; once it stops, the full picture a band at a time, the
        // preview shown until it's whole.
        var rays = 0
        var shown = preview
        if !moving && full.whole(for: key) {
            shown = full
        } else {
            if preview.key != key {
                preview.rays = 1
                guard trace(preview, buffer: buffer, uniforms: uniforms(for: preview), rows: 0..<previewSize.y) else { return nil }
                preview.key = key
                preview.rows = previewSize.y
                rays += previewSize.x * previewSize.y
            }
            if !moving {
                let budget = pace.withLock { $0 }
                if full.key != key {
                    full.key = key
                    full.rows = 0
                    full.rays = budget.raysPerPixel(pixels: fullSize.x * fullSize.y)
                }
                let rows = min(max(budget.raysPerFrame / max(fullSize.x * full.rays, 1), 4), fullSize.y - full.rows)
                if rows > 0 {
                    guard trace(full, buffer: buffer, uniforms: uniforms(for: full), rows: full.rows..<(full.rows + rows)) else { return nil }
                    full.rows += rows
                    rays += rows * fullSize.x * full.rays
                }
                if full.whole(for: key) { shown = full }
            }
        }
        let pace = self.pace
        let marched = rays
        buffer.addCompletedHandler { b in
            let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
            pace.withLock { $0.record(ms: ms, rays: marched) }
        }

        var w = uniforms(for: shown)
        if settings.tonearm {
            let now = ShadowKey(trace: key, full: shown === full, arm: arm, yaw: yaw, lift: lift)
            if let s = shadowed, s.stillGood(for: now) {
                w.view1.z = 1
            } else if drawShadow(buffer: buffer, uniforms: w, kept: shown, vinyl: vinyl) {
                shadowed = now
                w.view1.z = 1
            }
        }
        shownKept = shown
        return w
    }

    private var shownKept: Kept?

    /// Binds what `vz_vinyl_deck` reads besides the shared uniforms and textures.
    func bind(_ encoder: MTLRenderCommandEncoder, uniforms: VinylDeckUniforms) {
        var w = uniforms
        encoder.setFragmentBytes(&w, length: MemoryLayout<VinylDeckUniforms>.stride, index: 5)
        encoder.setFragmentTexture(shownKept?.colour, index: 6)
        encoder.setFragmentTexture(shownKept?.depth, index: 7)
        encoder.setFragmentTexture(shownKept?.normal, index: 8)
        encoder.setFragmentTexture(shadow, index: 10)
        encoder.setFragmentTexture(shownKept?.aux, index: 11)
    }

    /// Forgets the camera's glide and what's kept (the style was left, or the window closed).
    func reset() {
        motion = VinylCameraMotion()
        lastCamera = nil
        preview?.key = nil
        full?.key = nil
        shadowed = nil
        stand = 0
    }

    private func ensure(full size: SIMD2<Int>, preview small: SIMD2<Int>) -> Bool {
        if full?.size != size {
            full = nil
            shadow = nil
            full = Kept(device: device, size: size)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: max(size.x / 2, 1),
                                                             height: max(size.y / 2, 1), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            shadow = device.makeTexture(descriptor: d)
            shadowed = nil
        }
        if preview?.size != small {
            preview = Kept(device: device, size: small)
            shadowed = nil
        }
        return full != nil && preview != nil && shadow != nil
    }

    /// Draws rows `rows` of a kept picture (the rest of it is left as it was).
    private func trace(_ kept: Kept, buffer: MTLCommandBuffer, uniforms: VinylDeckUniforms, rows: Range<Int>) -> Bool {
        let pass = MTLRenderPassDescriptor()
        let whole = rows.count >= kept.size.y
        for (i, t) in [kept.colour, kept.depth, kept.normal, kept.aux].enumerated() {
            pass.colorAttachments[i].texture = t
            pass.colorAttachments[i].loadAction = whole ? .dontCare : .load
            pass.colorAttachments[i].storeAction = .store
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var w = uniforms
        encoder.setRenderPipelineState(tracePipeline)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(kept.size.x), height: Double(kept.size.y), znear: 0, zfar: 1))
        if !whole {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: rows.lowerBound, width: kept.size.x, height: rows.count))
        }
        encoder.setFragmentBytes(&w, length: MemoryLayout<VinylDeckUniforms>.stride, index: 5)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private func drawShadow(buffer: MTLCommandBuffer, uniforms: VinylDeckUniforms, kept: Kept, vinyl: VinylUniforms) -> Bool {
        guard let shadow else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = shadow
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var w = uniforms, v = vinyl
        encoder.setRenderPipelineState(shadowPipeline)
        encoder.setFragmentBytes(&v, length: MemoryLayout<VinylUniforms>.stride, index: 4)
        encoder.setFragmentBytes(&w, length: MemoryLayout<VinylDeckUniforms>.stride, index: 5)
        encoder.setFragmentTexture(kept.depth, index: 7)
        encoder.setFragmentTexture(kept.normal, index: 8)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
