//
// Vespertine: playback speed (varispeed). The values (clamped, rounded, snapped to 1), the menu's steps, the render path (a
// copy at 1, read faster or slower otherwise with the pitch following, no click on the way in or out, a copy again once
// back at 1, never integer words), which streams take it, and what the signal path says.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CVespertineRT
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Playback speed: the values")
struct PlaybackSpeedValueTests {
    @Test("Half speed to double speed; out of range is clamped, and what isn't a number is 1")
    func clamping() {
        #expect(PlaybackSpeed.clamped(0.1) == 0.5)
        #expect(PlaybackSpeed.clamped(3) == 2)
        for odd in [Double.nan, .infinity, -.infinity] { #expect(PlaybackSpeed.clamped(odd) == 1) }
    }

    @Test("Values are kept to hundredths, and the slider settles on 1 near it")
    func snapping() {
        #expect(PlaybackSpeed.rounded(0.8512) == 0.85)
        #expect(PlaybackSpeed.snapped(1.012) == 1)
        #expect(PlaybackSpeed.snapped(0.99) == 1)
        #expect(PlaybackSpeed.snapped(0.97) == 0.97)
    }

    @Test("The pitch moves an octave at half and double speed, nothing at 1")
    func pitch() {
        #expect(abs(PlaybackSpeed.semitones(0.5) + 12) < 1e-9)
        #expect(abs(PlaybackSpeed.semitones(2) - 12) < 1e-9)
        #expect(PlaybackSpeed.semitones(1) == 0)
        #expect(PlaybackSpeed.pitchCaption(1) == nil)
    }

    @Test("The presets: slowed, and a record at the other turntable speed")
    func presets() {
        #expect(PlaybackSpeed.Preset.slowed.speed == 0.85)
        #expect(abs(PlaybackSpeed.Preset.fortyFiveAtThirtyThree.speed - 100.0 / 135) < 1e-12)
        #expect(PlaybackSpeed.Preset.thirtyThreeAtFortyFive.speed == 1.35)
        #expect(PlaybackSpeed.Preset.normal.speed == 1)
        for preset in PlaybackSpeed.Preset.allCases { #expect(PlaybackSpeed.range.contains(preset.speed)) }
    }

    @Test("Slower and Faster move in whole steps of 0.05, and back the same number of times is exactly 1")
    func controls() {
        var speed = 1.0
        for _ in 0..<7 { speed = PlaybackSpeedControls.apply(.slower, to: speed) }
        #expect(speed == 0.65)
        for _ in 0..<7 { speed = PlaybackSpeedControls.apply(.faster, to: speed) }
        #expect(speed == 1)
        #expect(PlaybackSpeedControls.apply(.slower, to: 0.5) == 0.5)
        #expect(PlaybackSpeedControls.apply(.faster, to: 2) == 2)
        #expect(PlaybackSpeedControls.apply(.normal, to: 0.74) == 1)
        #expect(PlaybackSpeedControls.apply(.faster, to: 0.74) == 0.75)
        #expect(PlaybackSpeedControls.apply(.slower, to: 0.74) == 0.7)
        #expect(PlaybackSpeedControls.apply(.faster, to: 0.75) == 0.8)
    }
}

@Suite("Playback speed: the render path")
struct PlaybackSpeedRenderTests {
    private static let rate = 48_000.0

    private func render(_ ctx: OpaquePointer, _ frames: Int) -> [Float] {
        var out = [Float](repeating: 7, count: frames * 2)
        out.withUnsafeMutableBufferPointer { nrt_context_render_interleaved(ctx, $0.baseAddress!, UInt32(frames), 2) }
        return out
    }

    private func write(_ ring: OpaquePointer, _ samples: [Float]) {
        samples.withUnsafeBufferPointer { _ = nrt_ring_write(ring, $0.baseAddress!, UInt32(samples.count / 2)) }
    }

    /// 24-bit-like values over the whole range, interleaved.
    private func noise(_ frames: Int, from start: Int = 0) -> [Float] {
        (start * 2..<(start + frames) * 2).map { Float(Int32(truncatingIfNeeded: $0 &* 2_654_435_761) >> 8) / 8_388_608 }
    }

    private func tone(_ hz: Double, frames: Int) -> [Float] {
        (0..<frames).flatMap { i -> [Float] in let v = Float(0.5 * sin(2 * .pi * hz * Double(i) / Self.rate)); return [v, v] }
    }

    /// Upward zero crossings per second on the left channel.
    private func pitch(_ out: [Float]) -> Double {
        var first = -1, last = -1, count = 0
        for i in 1..<(out.count / 2) where out[2 * (i - 1)] < 0 && out[2 * i] >= 0 {
            if first < 0 { first = i }
            last = i
            count += 1
        }
        return count > 1 ? Double(count - 1) * Self.rate / Double(last - first) : 0
    }

    @Test("At 1 the output is a copy, bit for bit, and the interpolator is not in the path")
    func oneIsACopy() {
        let ring = nrt_ring_create(1 << 16, 2)!, ctx = nrt_context_create(ring, 1024)!
        defer { nrt_context_destroy(ctx); nrt_ring_destroy(ring) }
        nrt_context_set_gain(ctx, 1, 24)
        nrt_context_set_speed(ctx, 1, 4800)
        let input = noise(4096)
        write(ring, input)
        #expect(render(ctx, 4096) == input)
        #expect(!nrt_context_speed_engaged(ctx))
    }

    @Test("Slower reads fewer frames and lowers the pitch by the same ratio, at the same level", arguments: [0.85, 0.5, 100.0 / 135])
    func slower(speed: Double) {
        let ring = nrt_ring_create(1 << 18, 2)!, ctx = nrt_context_create(ring, 1024)!
        defer { nrt_context_destroy(ctx); nrt_ring_destroy(ring) }
        nrt_context_set_gain(ctx, 1, 0)
        write(ring, tone(1000, frames: 200_000))
        nrt_context_set_speed(ctx, speed, 0)
        _ = render(ctx, 4096)
        let before = nrt_ring_total_read(ring)
        let out = render(ctx, 48_000)
        let read = Double(nrt_ring_total_read(ring) - before) / 48_000
        #expect(abs(read - speed) < 0.002)
        #expect(abs(pitch(out) - 1000 * speed) < 1)
        let peak = out.map(abs).max() ?? 0
        #expect(abs(peak - 0.5) < 0.005)
        #expect(nrt_context_speed(ctx) == PlaybackSpeed.clamped(speed))
    }

    @Test("Faster filters out what would fold back below the output's Nyquist frequency")
    func fasterDoesNotAlias() {
        let ring = nrt_ring_create(1 << 18, 2)!, ctx = nrt_context_create(ring, 1024)!
        defer { nrt_context_destroy(ctx); nrt_ring_destroy(ring) }
        nrt_context_set_gain(ctx, 1, 0)
        // 16 kHz at double speed would be 32 kHz: above 24 kHz, it would fold down to 16 kHz.
        write(ring, tone(16_000, frames: 200_000))
        nrt_context_set_speed(ctx, 2, 0)
        _ = render(ctx, 4096)
        let out = render(ctx, 24_000)
        let rms = (out.reduce(0) { $0 + Double($1 * $1) } / Double(out.count)).squareRoot()
        #expect(20 * log10(rms / (0.5 / 2.0.squareRoot())) < -60)
    }

    @Test("Going slower and back to 1 doesn't click, and back at 1 the output is the ring's frames again, bit for bit")
    func inAndOut() {
        let ring = nrt_ring_create(1 << 20, 2)!, ctx = nrt_context_create(ring, 512)!
        defer { nrt_context_destroy(ctx); nrt_ring_destroy(ring) }
        nrt_context_set_gain(ctx, 1, 0)
        write(ring, tone(200, frames: 600_000))
        var out: [Float] = []
        for slice in 0..<600 {
            if slice == 100 { nrt_context_set_speed(ctx, 0.8, UInt32(Self.rate / PlaybackSpeed.glidePerSecond)) }
            if slice == 300 { nrt_context_set_speed(ctx, 1, UInt32(Self.rate / PlaybackSpeed.glidePerSecond)) }
            out += render(ctx, 512)
        }
        #expect(!nrt_context_speed_engaged(ctx))
        // The largest second difference is the tone's own: no step anywhere.
        var worst = 0.0
        for i in 2..<(out.count / 2) { worst = max(worst, abs(Double(out[2 * i] - 2 * out[2 * (i - 1)] + out[2 * (i - 2)]))) }
        let tone = 0.5 * pow(2 * .pi * 200 / Self.rate, 2)
        #expect(worst < tone * 1.05)
        // From here on, a copy.
        let next = Int(nrt_ring_total_read(ring))
        let copied = render(ctx, 2048)
        let expected = self.tone(200, frames: next + 2048).suffix(2048 * 2)
        #expect(copied == Array(expected))
    }

    @Test("Integer words and passthrough are never interpolated")
    func integerAndPassthrough() {
        for integer in [true, false] {
            let ring = nrt_ring_create(1 << 16, 2)!, ctx = nrt_context_create(ring, 1024)!
            defer { nrt_context_destroy(ctx); nrt_ring_destroy(ring) }
            if integer { nrt_context_set_integer(ctx, true) } else { nrt_context_set_passthrough(ctx, true) }
            nrt_context_set_speed(ctx, 0.75, 0)
            let input = noise(4096)
            write(ring, input)
            #expect(render(ctx, 4096) == input)
            #expect(nrt_ring_total_read(ring) == 4096)
            #expect(!nrt_context_speed_engaged(ctx))
        }
    }
}

@Suite("Playback speed: which streams take it")
struct PlaybackSpeedStreamTests {
    private func plan(mode: OutputPlan.Mode = .pcm) -> OutputPlan {
        var p = FormatPlanner.plan(source: SourceFormat(encoding: .pcm, codec: "FLAC", sampleRate: 48_000, bitDepth: 24, channels: 2),
                                   device: DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 2, supportsDoP: false))
        p.mode = mode
        return p
    }

    @Test("1, or nothing chosen, is none; anything else is applied to PCM")
    func pcm() {
        var s = EngineSettings()
        #expect(s.chosenSpeed == nil && s.appliedSpeed(plan: plan()) == nil)
        s.playbackSpeed = 1.0000001
        #expect(s.chosenSpeed == nil)
        s.playbackSpeed = 0.85
        #expect(s.appliedSpeed(plan: plan()) == 0.85)
        s.playbackSpeed = .nan
        #expect(s.chosenSpeed == nil)
    }

    @Test("DoP and bitstream never take it, and say why")
    func passthrough() {
        var s = EngineSettings()
        s.playbackSpeed = 0.85
        for mode in [OutputPlan.Mode.dop, .bitstream] {
            #expect(s.appliedSpeed(plan: plan(mode: mode)) == nil)
            #expect(SpeedBypass.reason(for: plan(mode: mode)) == .passthrough)
        }
    }
}

@Suite("Playback speed: what the signal path says")
struct PlaybackSpeedSignalPathTests {
    private func path() -> SignalPath {
        let source = SourceFormat(encoding: .pcm, codec: "FLAC", sampleRate: 48_000, bitDepth: 24, channels: 2)
        let device = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 2, supportsDoP: false)
        return SignalPath(source: source, decoderName: "Test", plan: FormatPlanner.plan(source: source, device: device),
                          applied: AppliedFormat(sampleRate: 48_000, physicalBitDepth: 32, physicalIsInteger: false, virtualChannels: 2, exclusive: true, bufferFrames: 512),
                          deviceName: "DAC", deviceUID: "DAC", deviceProfile: DeviceProfile(kind: .usbDAC, tag: "USB", canBeBitPerfect: true, symbol: "speaker"), volume: .fixed)
    }

    @Test("At 1 a bit-perfect path stays bit-perfect; at any other speed it isn't and the badge says the speed")
    func badge() {
        var p = path()
        #expect(p.isBitPerfect && p.statusLine == "BIT-PERFECT")
        p.speed = 0.85
        #expect(!p.isBitPerfect && p.modifiesSamples)
        #expect(p.statusLine == "SPEED · 0.85×")
        p.speed = 1
        #expect(p.isBitPerfect)
    }

    @Test("A speed that is chosen but not applied changes nothing about the claim")
    func bypassed() {
        var p = path()
        p.bypassedSpeed = .passthrough
        #expect(p.isBitPerfect && !p.modifiesSamples)
    }
}
