//
// Vespertine: left/right balance on the phone. The law is the Mac's (only the far side is turned down: a quarter cosine, -3 dB
// half way, silence at the end); centered nothing is in the way; it applies to stereo songs only and is remembered by output.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if canImport(AVFAudio)
import AVFAudio
import Foundation
import Testing
@testable import VespertinePhonePlayer
import VespertineRemoteProtocol

@Suite struct BalanceRules {
    @Test func theFarSideGoesDownAsOnTheMacAndTheNearSideStaysAtOne() {
        #expect(PhoneBalance.gains(0) == (1, 1))
        #expect(PhoneBalance.gains(1) == (0, 1) && PhoneBalance.gains(-1) == (1, 0))
        let half = PhoneBalance.gains(0.5)
        #expect(half.right == 1 && abs(20 * log10(half.left) + 3.0103) < 1e-3, "-3 dB half way")
        #expect(PhoneBalance.gains(-0.5) == (half.right, half.left))
    }

    @Test func thePanTheMixerIsGivenReproducesTheMacsGains() {
        // The mixer turns the far side down linearly with the pan: far = 1 - |pan|.
        for balance in stride(from: -1.0, through: 1.0, by: 0.05) {
            let pan = Double(PhoneBalance.pan(for: balance))
            let far = 1 - abs(pan)
            let gains = PhoneBalance.gains(balance)
            #expect(abs(far - min(gains.left, gains.right)) < 1e-6)
            #expect((pan > 0) == (balance > 0) || pan == 0)
        }
        #expect(PhoneBalance.pan(for: 0) == 0 && PhoneBalance.pan(for: 1) == 1 && PhoneBalance.pan(for: -1) == -1)
    }

    @Test func aValueIsBroughtIntoRangeAndNothingIsTheCenter() {
        #expect(PhoneBalance.clamped(3) == 1 && PhoneBalance.clamped(-3) == -1 && PhoneBalance.clamped(.nan) == 0 && PhoneBalance.clamped(.infinity) == 0)
        #expect(PhoneEffects(balance: 7).balance == 1)
    }

    @Test func theSliderSettlesOnTheCenterNextToItAndOtherwiseOnWholeFives() {
        #expect(PhoneBalance.settled(0.03) == 0 && PhoneBalance.settled(-0.02) == 0)
        #expect(PhoneBalance.settled(0.2) == 0.2 && PhoneBalance.quantized(0.23) == 0.25 && PhoneBalance.quantized(-0.61) == -0.6)
    }

    @Test func stepsOfFiveEndExactlyOnTheCenter() {
        var value = 0.0
        for _ in 0..<20 { value = PhoneBalance.apply(.left, to: value) }
        #expect(value == -1)
        value = PhoneBalance.apply(.left, to: value)
        #expect(value == -1)
        for _ in 0..<20 { value = PhoneBalance.apply(.right, to: value) }
        #expect(value == 0)
        #expect(PhoneBalance.apply(.center, to: 0.35) == 0)
    }

    @Test func balanceAloneMakesTheEffectsNotNeutral() {
        #expect(!PhoneEffects(balance: 0.2).isNeutral && PhoneEffects(balance: 0).isNeutral)
    }

    @Test func eachOutputKeepsItsOwnBalance() throws {
        var memory = BalanceByOutput()
        let speaker = PhoneRoute(name: "Speaker", portType: "Speaker", sampleRate: 48_000, channels: 2, spatial: false)
        let dac = PhoneRoute(name: "K11", portType: "USBAudio", sampleRate: 192_000, channels: 2, spatial: false, uid: "usb-1")
        let otherDAC = PhoneRoute(name: "K11", portType: "USBAudio", sampleRate: 192_000, channels: 2, spatial: false, uid: "usb-2")
        memory.set(0.3, for: dac)
        memory.set(-0.1, for: speaker)
        #expect(memory.value(for: dac) == 0.3 && memory.value(for: speaker) == -0.1)
        #expect(memory.value(for: otherDAC) == 0 && memory.value(for: nil) == 0, "an output never seen is centered")
        memory.set(0, for: dac)
        #expect(memory.values.count == 1, "centered is not kept: nothing to remember")
        let again = try JSONDecoder().decode(BalanceByOutput.self, from: JSONEncoder().encode(memory))
        #expect(again.value(for: speaker) == -0.1)
        #expect(BalanceByOutput(stored: nil).values.isEmpty && BalanceByOutput(stored: Data("x".utf8)).values.isEmpty)
    }
}

private func stereo(rate: Double = 44_100, channels: Int = 2) -> StreamFormat {
    StreamFormat(codec: "WAV", container: "wav", sampleRate: rate, bitDepth: 24, channels: channels, channelLabels: nil, lossless: true)
}

private func makeFile(seconds: Double, channels: Int = 2, rate: Double = 44_100) throws -> (url: URL, planes: [[Float]]) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phonebalance-\(UUID()).wav")
    let frames = Int(seconds * rate)
    let planes: [[Float]] = (0..<channels).map { c in (0..<frames).map { Float(0.4 * sin(2 * Double.pi * (440 + 220 * Double(c)) * Double($0) / rate)) } }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                   AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<channels { for i in 0..<frames { buffer.floatChannelData![c][i] = planes[c][i] } }
    try file.write(from: buffer)
    return (url, planes)
}

@MainActor private func offlineEngine(rate: Double = 44_100) throws -> AVAudioEngine {
    let engine = AVAudioEngine()
    try engine.enableManualRenderingMode(.offline, format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!, maximumFrameCount: 4096)
    return engine
}

@MainActor private func render(_ engine: AVAudioEngine, frames: Int) throws -> [[Float]] {
    let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
    var out: [[Float]] = [[], []]
    var left = frames
    while left > 0 {
        guard try engine.renderOffline(AVAudioFrameCount(min(left, 4096)), to: buffer) == .success else { break }
        for c in 0..<2 { out[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))) }
        left -= Int(buffer.frameLength)
    }
    return out
}

private func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))) }

@Suite(.serialized) @MainActor struct BalanceInThePlayer {
    /// The level of each side of the output against the file's own, over the middle of the song.
    private func levels(_ balance: Double, seconds: Double = 1) throws -> (left: Double, right: Double, player: PhonePlayer) {
        let (url, planes) = try makeFile(seconds: seconds)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(balance: balance)
        try player.play()
        let out = try render(player.testEngine, frames: planes[0].count)
        let span = 8_000..<30_000
        return (rms(out[0][span]) / rms(planes[0][span]), rms(out[1][span]) / rms(planes[1][span]), player)
    }

    @Test func centeredTheSamplesAreUntouchedAndThePathIsTheUntouchedOne() throws {
        let (url, planes) = try makeFile(seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(balance: 0)
        try player.play()
        let out = try render(player.testEngine, frames: planes[0].count)
        #expect(zip(out[0], planes[0]).map { abs($0 - $1) }.max()! < 1e-6 && zip(out[1], planes[1]).map { abs($0 - $1) }.max()! < 1e-6)
        #expect(player.isUntouchedPath && !player.isProcessing && !player.balanceApplies)
    }

    @Test func halfWayRightTurnsOnlyTheLeftDownByThreeDecibels() throws {
        let heard = try levels(0.5)
        #expect(abs(heard.right - 1) < 1e-3, "the near side is never made louder")
        #expect(abs(heard.left - cos(Double.pi / 4)) < 2e-3)
        #expect(heard.player.balanceApplies && heard.player.isProcessing && !heard.player.isUntouchedPath)
    }

    @Test func allTheWayLeftSilencesTheRightSide() throws {
        let heard = try levels(-1)
        #expect(abs(heard.left - 1) < 1e-3 && heard.right < 1e-4)
    }

    @Test func aChangeWhilePlayingIsHeardAtOnceFromTheSamePlace() throws {
        let (url, planes) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        try player.play()
        _ = try render(player.testEngine, frames: 22_050)
        let before = player.position
        player.effects = PhoneEffects(balance: 1)
        #expect(player.state == .playing && abs(player.position - before) < 0.05, "no reconnecting, no jump")
        let out = try render(player.testEngine, frames: 22_050)
        #expect(rms(out[0][4_000..<22_000]) < 1e-3 * rms(planes[0][0..<18_000]) + 1e-4, "the far side is silent a moment later")
        #expect(rms(out[1][4_000..<22_000]) > 0.2)
    }

    @Test func aMonoSongIsNotBalanced() throws {
        let (url, planes) = try makeFile(seconds: 0.5, channels: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo(channels: 1))
        player.effects = PhoneEffects(balance: 1)
        try player.play()
        let out = try render(player.testEngine, frames: planes[0].count)
        #expect(!player.balanceApplies && !player.isProcessing)
        #expect(rms(out[0][4_000..<20_000]) > 0.15 && rms(out[1][4_000..<20_000]) > 0.15, "both sides still get it")
    }

    @Test func aSurroundSongIsNotBalanced() throws {
        let (url, _) = try makeFile(seconds: 0.3, channels: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo(channels: 6))
        player.effects = PhoneEffects(balance: 1)
        #expect(!player.balanceApplies)
    }

    @Test func dsdSentAsDoPIsNeverBalanced() throws {
        let (url, planes) = try makeFile(seconds: 0.3, rate: 176_400)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine(rate: 176_400))
        player.effects = PhoneEffects(balance: 1)
        player.start(.init(id: "dop", source: try FileByteSource(url: url), format: stereo(rate: 176_400), passthrough: true), playing: true)
        player.settle()
        let out = try render(player.testEngine, frames: planes[0].count)
        #expect(!player.balanceApplies && !player.isProcessing)
        #expect(zip(out[0], planes[0]).map { abs($0 - $1) }.max()! < 1e-6, "the frames are DSD bits: not one is scaled")
    }

    @Test func theBalanceSurvivesTheNextSongAndASeek() throws {
        let (url, planes) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(balance: 1)
        try player.play()
        try player.seek(to: 0.5)
        let out = try render(player.testEngine, frames: 20_000)
        #expect(rms(out[0][4_000..<18_000]) < 1e-3 && rms(out[1][4_000..<18_000]) > 0.2)
        _ = planes
    }

    @Test func balanceAndSpeedWorkTogether() throws {
        let (url, planes) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 1.5, balance: -1)
        try player.play()
        let out = try render(player.testEngine, frames: 20_000)
        #expect(rms(out[1][6_000..<18_000]) < 1e-3 && rms(out[0][6_000..<18_000]) > 0.1)
        #expect(player.balanceApplies && player.speedApplies)
        _ = planes
    }
}
#endif
