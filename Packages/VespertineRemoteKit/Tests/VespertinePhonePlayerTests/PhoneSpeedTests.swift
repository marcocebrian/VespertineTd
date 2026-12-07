//
// Vespertine: playback speed on the phone. The steps and presets are the Mac's; at 1.00x nothing is in the path (the samples
// come out bit for bit as before); away from 1 the song plays faster or slower with its pitch following (or kept), from the
// same place, and is said to be processed.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if canImport(AVFAudio)
import AVFAudio
import Foundation
import Testing
import VespertineRemoteProtocol
@testable import VespertinePhonePlayer

@Suite struct SpeedRules {
    @Test func theRangeIsHalfToDoubleInStepsOfFiveHundredths() {
        #expect(PhoneSpeed.range == 0.5...2)
        #expect(PhoneSpeed.step == 0.05)
        #expect(PhoneSpeed.clamped(0.1) == 0.5 && PhoneSpeed.clamped(9) == 2)
        #expect(PhoneSpeed.clamped(.nan) == 1 && PhoneSpeed.clamped(.infinity) == 1, "anything that isn't a number is normal speed")
    }

    @Test func aValueIsKeptToHundredthsSoWhatIsShownIsWhatPlays() {
        #expect(PhoneSpeed.rounded(0.8500001) == 0.85)
        #expect(PhoneSpeed.rounded(1.004) == 1)
    }

    @Test func theSliderSettlesOnNormalSpeedWhenLetGoNextToIt() {
        #expect(PhoneSpeed.snapped(1.01) == 1 && PhoneSpeed.snapped(0.99) == 1)
        #expect(PhoneSpeed.snapped(1.03) == 1.03)
    }

    @Test func aDragSettlesOnTheNearestStepSoTheSliderMovesInTheButtonsSteps() {
        #expect(PhoneSpeed.quantized(1.02) == 1 && PhoneSpeed.quantized(1.03) == 1.05)
        #expect(PhoneSpeed.quantized(0.5) == 0.5 && PhoneSpeed.quantized(2) == 2 && PhoneSpeed.quantized(0.874) == 0.85)
        #expect(PhoneSpeed.quantized(.nan) == 1)
    }

    @Test func stepsOneWayAndBackEndExactlyOnNormalSpeed() {
        var speed = 1.0
        for _ in 0..<7 { speed = PhoneSpeed.apply(.slower, to: speed) }
        #expect(speed == 0.65)
        for _ in 0..<7 { speed = PhoneSpeed.apply(.faster, to: speed) }
        #expect(speed == 1)
        #expect(PhoneSpeed.apply(.normal, to: 1.7) == 1)
    }

    @Test func aValueBetweenStepsMovesToTheNextStepInTheDirectionPressed() {
        #expect(PhoneSpeed.apply(.faster, to: 1.07) == 1.1)
        #expect(PhoneSpeed.apply(.slower, to: 1.07) == 1.05)
    }

    @Test func theEndsOfTheRangeStayPut() {
        #expect(PhoneSpeed.apply(.slower, to: 0.5) == 0.5)
        #expect(PhoneSpeed.apply(.faster, to: 2) == 2)
    }

    @Test func thePresetsAreTheMacsAndNormalIsExactlyOne() {
        #expect(PhoneSpeed.Preset.allCases.map(\.speed).map { PhoneSpeed.rounded($0) } == [0.85, 0.74, 1.35, 1])
        #expect(PhoneSpeed.Preset.normal.speed == 1)
        #expect(PhoneSpeed.Preset.allCases.map(\.speed).allSatisfy { PhoneSpeed.range.contains($0) })
    }

    @Test func theSemitonesAreAnOctaveForADoubling() {
        #expect(PhoneSpeed.semitones(2) == 12 && PhoneSpeed.semitones(0.5) == -12 && PhoneSpeed.semitones(1) == 0)
    }

    @Test func theSliderIsALogarithmicScaleSoHalfAndDoubleAreEquallyFarFromNormal() {
        #expect(PhoneSpeed.position(of: 1) == 0.5)
        #expect(PhoneSpeed.position(of: 0.5) == 0 && PhoneSpeed.position(of: 2) == 1)
        #expect(abs(PhoneSpeed.speed(atPosition: 0.75) - 1.4142135) < 1e-6)
        #expect(PhoneSpeed.speed(atPosition: -3) == 0.5 && PhoneSpeed.speed(atPosition: 9) == 2)
    }

    @Test func theEffectsAreNeutralUntilAskedFor() {
        let effects = PhoneEffects()
        #expect(effects.speed == 1 && !effects.keepsPitch && effects.isNeutral)
        #expect(!PhoneEffects(speed: 0.85).isNeutral)
        #expect(PhoneEffects(speed: 1, keepsPitch: true).isNeutral, "Keep Pitch alone changes nothing: at normal speed there is no pitch to keep")
    }

    @Test func theEffectsAreKeptAndReadBackAsTheyWere() throws {
        let kept = try JSONEncoder().encode(PhoneEffects(speed: 0.85, keepsPitch: true))
        #expect(try JSONDecoder().decode(PhoneEffects.self, from: kept) == PhoneEffects(speed: 0.85, keepsPitch: true))
        // What an older build stored (nothing) and what is garbage both come back as neutral.
        #expect(try JSONDecoder().decode(PhoneEffects.self, from: Data("{}".utf8)) == PhoneEffects())
        #expect(PhoneEffects(stored: nil) == PhoneEffects() && PhoneEffects(stored: Data("nope".utf8)) == PhoneEffects())
        #expect(PhoneEffects(speed: 9).speed == 2, "a value out of range is brought into it")
    }
}

private func stereo(rate: Double = 44_100) -> StreamFormat {
    StreamFormat(codec: "WAV", container: "wav", sampleRate: rate, bitDepth: 24, channels: 2, channelLabels: nil, lossless: true)
}

/// A file of `seconds` of a 440 Hz tone on the left and 660 Hz on the right.
private func makeFile(seconds: Double, rate: Double = 44_100) throws -> (url: URL, planes: [[Float]]) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phonespeed-\(UUID()).wav")
    let frames = Int(seconds * rate)
    let planes: [[Float]] = [440, 660].map { hz in (0..<frames).map { Float(0.4 * sin(2 * Double.pi * hz * Double($0) / rate)) } }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                   AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 { for i in 0..<frames { buffer.floatChannelData![c][i] = planes[c][i] } }
    try file.write(from: buffer)
    return (url, planes)
}

@MainActor private func offlineEngine(rate: Double = 44_100) throws -> AVAudioEngine {
    let engine = AVAudioEngine()
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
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

/// The pitch of a tone in hertz, from its rising zero crossings.
private func hertz(_ samples: ArraySlice<Float>, rate: Double = 44_100) -> Double {
    var crossings: [Int] = []
    var previous = samples.first ?? 0
    for (index, value) in zip(samples.indices, samples) where index > samples.startIndex {
        if previous < 0, value >= 0 { crossings.append(index) }
        previous = value
    }
    guard let first = crossings.first, let last = crossings.last, crossings.count > 2 else { return 0 }
    return Double(crossings.count - 1) * rate / Double(last - first)
}

/// Waits (on the main actor, letting its tasks run) until `condition` holds; counted, not timed.
@MainActor private func wait(until condition: () -> Bool) async throws {
    var looks = 0
    while !condition() {
        if looks == 500 { Issue.record("the condition never held"); return }
        looks += 1
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite(.serialized) @MainActor struct SpeedInThePlayer {
    @Test func atNormalSpeedNothingIsInThePathAndTheSamplesAreUntouched() throws {
        let (url, planes) = try makeFile(seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        #expect(player.effects.isNeutral && player.isUntouchedPath && !player.isProcessing)
        try player.play()
        let out = try render(player.testEngine, frames: planes[0].count)
        #expect(zip(out[0], planes[0]).map { abs($0 - $1) }.max()! < 1e-6)
    }

    @Test func doubleSpeedPlaysTheSongInHalfTheTimeAndAnOctaveUp() throws {
        let (url, _) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 2)
        try player.play()
        let out = try render(player.testEngine, frames: 44_100)
        player.tick()
        #expect(abs(player.position - 2) < 0.15, "a second of output is two seconds of song")
        #expect(abs(hertz(out[0][8_000..<40_000]) - 880) < 12, "pitch follows speed: 440 Hz sounds at 880 Hz")
        #expect(player.isProcessing && !player.isUntouchedPath)
    }

    @Test func halfSpeedWithPitchFollowingSoundsAnOctaveDown() throws {
        let (url, _) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 0.5)
        try player.play()
        let out = try render(player.testEngine, frames: 44_100)
        #expect(abs(hertz(out[0][8_000..<40_000]) - 220) < 6)
        #expect(abs(player.position - 0.5) < 0.15)
    }

    @Test func keepingThePitchSlowsTheSongAndLeavesTheNoteAlone() throws {
        let (url, _) = try makeFile(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 0.5, keepsPitch: true)
        try player.play()
        let out = try render(player.testEngine, frames: 44_100)
        #expect(abs(hertz(out[0][12_000..<40_000]) - 440) < 8, "still 440 Hz at half speed")
        #expect(abs(player.position - 0.5) < 0.15, "and still half as fast")
    }

    @Test func changingTheSpeedWhilePlayingCarriesOnFromTheSamePlace() throws {
        let (url, _) = try makeFile(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        try player.play()
        _ = try render(player.testEngine, frames: 22_050)
        let before = player.position
        player.effects = PhoneEffects(speed: 1.5)
        #expect(player.state == .playing)
        #expect(abs(player.position - before) < 0.1, "no jump back to the start and none forward")
        player.effects = PhoneEffects(speed: 1.5, keepsPitch: true)
        #expect(abs(player.position - before) < 0.1)
    }

    @Test func backAtNormalSpeedTheSamplesAreUntouchedAgain() throws {
        let (url, planes) = try makeFile(seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 1.3)
        #expect(player.isProcessing)
        player.effects = PhoneEffects()
        #expect(!player.isProcessing && player.isUntouchedPath)
        try player.play()
        let out = try render(player.testEngine, frames: 20_000)
        #expect(zip(out[0], planes[0]).map { abs($0 - $1) }.max()! < 1e-6, "the effect left the path: bit for bit as before")
    }

    @Test func aStoppedSongIsAlsoReadyWithTheNewSpeed() throws {
        let (url, _) = try makeFile(seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.effects = PhoneEffects(speed: 0.75)
        #expect(player.state == .ready && player.position == 0)
        player.effects = PhoneEffects()
        #expect(player.state == .ready && player.position == 0)
    }

    @Test func dsdSentAsDoPIsNeverChanged() throws {
        let (url, _) = try makeFile(seconds: 0.5, rate: 176_400)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine(rate: 176_400))
        player.effects = PhoneEffects(speed: 0.5)
        player.start(.init(id: "dop", source: try FileByteSource(url: url), format: stereo(rate: 176_400), passthrough: true), playing: false)
        player.settle()
        #expect(!player.isProcessing, "DoP frames are DSD bits: scaling them in time would destroy them")
        #expect(player.testEngine.attachedNodes.allSatisfy { !($0 is AVAudioUnitTimePitch) && !($0 is AVAudioUnitVarispeed) } )
    }

    @Test func aDoPSongNeverJoinsAPlainOneWithoutAGap() async throws {
        let (first, _) = try makeFile(seconds: 0.3)
        let (second, _) = try makeFile(seconds: 0.3)
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let player = PhonePlayer(engine: try offlineEngine())
        player.scheduleAhead = 30
        var scheduled: [String] = []
        player.onScheduledNext = { scheduled.append($0) }
        player.start(.init(id: "a", source: try FileByteSource(url: first), format: stereo()), playing: true)
        player.setFollowing(.init(id: "b", source: try FileByteSource(url: second), format: stereo(), passthrough: true))
        player.settle()
        _ = try render(player.testEngine, frames: 14_000)
        player.settle()
        player.tick()
        try await wait { player.state == .ready }
        #expect(scheduled.isEmpty, "the graph for one is not the graph for the other: they are two starts, not one run")
    }
}

@Suite struct SpeedTellsTheScreens {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theLockScreenAndTheScrubberCountAtTheSpeedTheSongPlaysAt() {
        var anchor = PositionAnchor(position: 10, at: start, moving: true, rate: 1.5)
        #expect(abs(anchor.expected(at: start.addingTimeInterval(10)) - 25) < 1e-9)
        // A song playing on at that speed is still not news.
        var told = 0
        for step in 1...80 {
            let elapsed = Double(step) * 0.25
            if anchor.read(10 + elapsed * 1.5, moving: true, rate: 1.5, at: start.addingTimeInterval(elapsed)) { told += 1 }
        }
        #expect(told == 0)
        // A new speed is news, and the anchor carries it.
        let toldOfTheNewSpeed = anchor.read(40, moving: true, rate: 0.5, at: start.addingTimeInterval(20))
        #expect(toldOfTheNewSpeed)
        #expect(anchor.rate == 0.5)
    }

    @Test func anAnchorAtNormalSpeedCountsAsBefore() {
        let anchor = PositionAnchor(position: 10, at: start, moving: true)
        #expect(anchor.rate == 1 && anchor.expected(at: start.addingTimeInterval(5)) == 15)
    }

    private let queue: PhoneQueue = {
        var queue = PhoneQueue()
        queue.play([TrackSummary(id: 1, title: "A", artist: "B", album: "C", albumKey: "c", duration: 200, trackNumber: 1, discNumber: 1,
                                 format: "FLAC · 16/44.1", artworkKey: nil, favorite: false)], startAt: 0)
        return queue
    }()

    private func card(rate: Double, playing: Bool = true) throws -> NowPlayingCard {
        try #require(NowPlayingCard(queue: queue, nowPlaying: queue.current, duration: 200, position: 5, playing: playing, rate: rate, at: start))
    }

    @Test func theLockScreenIsToldTheSpeedAndAChangeOfItIsNews() throws {
        let slow = try card(rate: 0.8)
        #expect(slow.rate == 0.8 && slow.expected(at: start.addingTimeInterval(10)) == 13)
        #expect(try card(rate: 1).isNews(after: slow), "the same song, now at normal speed: the lock screen's own counting is wrong")
        #expect(try !slow.isNews(after: card(rate: 0.8)))
        #expect(try card(rate: 0.8, playing: false).rate == 0.8)
    }

    @Test func aRemoteCountsAlongAtTheSpeedTheSongPlaysAt() throws {
        func state(speed: Double?) -> PlayerState {
            PlayerState(playback: .playing, loading: false, nowPlaying: nil, position: 10, positionAt: start, duration: 300, shuffle: false,
                        repeatMode: .off, signal: nil, output: nil, volume: VolumeState(route: .fixed, level: nil, muted: false),
                        waitingFor: nil, error: nil, transitions: nil, speed: speed)
        }
        #expect(state(speed: 2).expectedPosition(at: start.addingTimeInterval(5)) == 20)
        #expect(state(speed: nil).expectedPosition(at: start.addingTimeInterval(5)) == 15, "a Mac, or a phone at normal speed, says nothing: 1")
        #expect(state(speed: 2).differs(from: state(speed: nil)), "a new speed is news to whoever shows the state")
        let sent = try JSONEncoder().encode(state(speed: 0.85))
        #expect(try JSONDecoder().decode(PlayerState.self, from: sent).speed == 0.85)
        // What a Mac from before speed sends has no such key.
        let old = try JSONEncoder().encode(state(speed: nil))
        #expect(!String(decoding: old, as: UTF8.self).contains("speed"))
        #expect(try JSONDecoder().decode(PlayerState.self, from: old).speed == nil)
    }
}
#endif
