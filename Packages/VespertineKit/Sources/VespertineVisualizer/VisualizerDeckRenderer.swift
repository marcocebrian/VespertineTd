//
// Vespertine: the Vinyl style's turntables in 3D (VisualizerDeckShaders). The deck is marched into a few textures only
// when the camera, the model or the window changes (at half size while the camera glides), and the tonearm's shadow
// on it only when the arm moves; each frame then lights the record and the lights and draws the arm over it.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Metal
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

    init(camera: VinylCamera, deck: TurntableDeck, view: VisualizerVinylView) {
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
                       dt: Double, calm: Bool) -> VinylCamera {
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
                               titleRoom: titleRoom)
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

/// The 3D turntables' passes and what they keep between frames.
@MainActor
final class VinylDeckRenderer {
    /// The most pixels the kept picture has (more than this, and it's drawn smaller and stretched to the window).
    nonisolated static let maxKeptPixels = 2_400_000.0

    let scenePipeline: MTLRenderPipelineState
    private let device: MTLDevice
    private let tracePipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private var colour: MTLTexture?
    private var depth: MTLTexture?
    private var normal: MTLTexture?
    private var shadow: MTLTexture?
    private var traced: TraceKey?
    private var shadowed: ShadowKey?
    private var lastCamera: VinylCamera?
    var motion = VinylCameraMotion()
    /// The camera as last drawn (for clicks).
    private(set) var camera: VinylCamera?

    private struct TraceKey: Equatable {
        var camera: VinylCamera
        var deck: TurntableDeck
        var size: SIMD2<Int>
    }

    private struct ShadowKey: Equatable {
        var trace: TraceKey
        var arm: TonearmGeometry
        var yaw: Double
        var lift: Double

        func stillGood(for now: ShadowKey) -> Bool {
            trace == now.trace && arm == now.arm && abs(yaw - now.yaw) < 0.002 && abs(lift - now.lift) < 0.5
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
    }

    /// The kept picture's size for a window of `size` pixels.
    nonisolated static func keptSize(for size: CGSize) -> SIMD2<Int> {
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1)
        let k = min(1, (maxKeptPixels / (w * h)).squareRoot())
        return SIMD2(max(Int(w * k), 1), max(Int(h * k), 1))
    }

    /// Follows the camera while the flat top-down picture is drawn instead (so a change of view glides from it).
    func follow(size: CGSize, settings: VisualizerSettings, flatTop: (CGPoint, Double), dt: Double, calm: Bool) {
        let cam = motion.step(view: .top, deck: settings.turntable.deck, size: size, stylus: .zero, sleeve: 0, place: 0,
                              titleRoom: 0, flatTop: flatTop, dt: dt, calm: calm)
        lastCamera = cam
        camera = cam
    }

    /// Readies this frame: the camera, and the deck and the arm's shadow drawn again if they must be. Returns the
    /// uniforms for `vz_vinyl_deck`, or nil if the textures couldn't be made (the caller falls back to the top view).
    func prepare(buffer: MTLCommandBuffer, size: CGSize, settings: VisualizerSettings, cover: VisualizerCoverPose,
                 titleRoom: Double, flatTop: (CGPoint, Double)?, vinyl: VinylUniforms, arm: TonearmGeometry, yaw: Double,
                 lift: Double, platterSpeed: Double, dt: Double, calm: Bool) -> VinylDeckUniforms? {
        let deck = settings.turntable.deck
        let full = Self.keptSize(for: size)
        guard ensureTextures(full) else { return nil }
        let tip = arm.stylus(yaw: yaw)
        let cam = motion.step(view: settings.vinylView, deck: deck, size: size,
                              stylus: SIMD3(tip.x, tip.y, lift * VinylGeometry.unitsPerMM),
                              sleeve: cover.layout, place: cover.place, titleRoom: titleRoom, flatTop: flatTop, dt: dt,
                              calm: calm)
        // While the camera moves, the deck is drawn at half size each frame; once it stops, once more in full.
        let moving = lastCamera.map { $0 != cam } ?? false
        lastCamera = cam
        camera = cam
        let kept = moving ? SIMD2(max(full.x / 2, 1), max(full.y / 2, 1)) : full
        var w = VinylDeckUniforms(camera: cam, deck: deck, view: settings.vinylView)
        w.view0.x = Float(kept.x)
        w.view0.y = Float(kept.y)
        w.view0.z = Float(Double(kept.x) / max(Double(size.width), 1))
        w.view1.x = settings.turntable == .studio ? Float(min(max(platterSpeed, 0), 1)) : 0
        let key = TraceKey(camera: cam, deck: deck, size: kept)
        if traced != key {
            guard trace(buffer: buffer, uniforms: w, size: kept) else { return nil }
            traced = key
            shadowed = nil
        }
        if settings.tonearm {
            let now = ShadowKey(trace: key, arm: arm, yaw: yaw, lift: lift)
            if let s = shadowed, s.stillGood(for: now) {
                w.view1.z = 1
            } else if drawShadow(buffer: buffer, uniforms: w, vinyl: vinyl) {
                shadowed = now
                w.view1.z = 1
            }
        }
        return w
    }

    /// Binds what `vz_vinyl_deck` reads besides the shared uniforms and textures.
    func bind(_ encoder: MTLRenderCommandEncoder, uniforms: VinylDeckUniforms) {
        var w = uniforms
        encoder.setFragmentBytes(&w, length: MemoryLayout<VinylDeckUniforms>.stride, index: 5)
        encoder.setFragmentTexture(colour, index: 6)
        encoder.setFragmentTexture(depth, index: 7)
        encoder.setFragmentTexture(normal, index: 8)
        encoder.setFragmentTexture(shadow, index: 10)
    }

    /// Forgets the camera's glide and what's kept (the style was left, or the window closed).
    func reset() {
        motion = VinylCameraMotion()
        lastCamera = nil
        traced = nil
        shadowed = nil
    }

    private func ensureTextures(_ size: SIMD2<Int>) -> Bool {
        if colour?.width == size.x && colour?.height == size.y, depth != nil, normal != nil, shadow != nil { return true }
        func make(_ format: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        colour = make(.rgba16Float, size.x, size.y)
        depth = make(.r32Float, size.x, size.y)
        normal = make(.rgba16Float, size.x, size.y)
        shadow = make(.r8Unorm, max(size.x / 2, 1), max(size.y / 2, 1))
        traced = nil
        shadowed = nil
        return colour != nil && depth != nil && normal != nil && shadow != nil
    }

    private func trace(buffer: MTLCommandBuffer, uniforms: VinylDeckUniforms, size: SIMD2<Int>) -> Bool {
        let pass = MTLRenderPassDescriptor()
        for (i, t) in [colour, depth, normal].enumerated() {
            pass.colorAttachments[i].texture = t
            pass.colorAttachments[i].loadAction = .dontCare
            pass.colorAttachments[i].storeAction = .store
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var w = uniforms
        encoder.setRenderPipelineState(tracePipeline)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(size.x), height: Double(size.y), znear: 0, zfar: 1))
        encoder.setFragmentBytes(&w, length: MemoryLayout<VinylDeckUniforms>.stride, index: 5)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private func drawShadow(buffer: MTLCommandBuffer, uniforms: VinylDeckUniforms, vinyl: VinylUniforms) -> Bool {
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
        encoder.setFragmentTexture(depth, index: 7)
        encoder.setFragmentTexture(normal, index: 8)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
