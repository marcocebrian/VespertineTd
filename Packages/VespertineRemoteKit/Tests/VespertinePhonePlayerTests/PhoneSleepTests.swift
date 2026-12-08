//
// Vespertine: the sleep timer and the ReplayGain preamp on the phone. The timer fades the last seconds and pauses, or pauses
// at the end of the song; off, nothing is in the way. The preamp moves the ReplayGain the way the Mac's does.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertineRemoteProtocol
@testable import VespertinePhonePlayer

@Suite struct SleepRules {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func offDoesNothingWhateverHappens() {
        var clock = SleepClock()
        #expect(clock.mode == .off && clock.deadline == nil)
        #expect(clock.step(now: start.addingTimeInterval(99_999), position: 1, duration: 2, rate: 1, playing: true) == .nothing)
    }

    @Test func aTimerFadesTheLastTenSecondsAndThenPauses() {
        var clock = SleepClock()
        clock.set(.after(minutes: 15), now: start)
        #expect(clock.deadline == start.addingTimeInterval(900))
        #expect(clock.step(now: start.addingTimeInterval(800), position: 0, duration: 200, rate: 1, playing: true) == .nothing)
        #expect(clock.step(now: start.addingTimeInterval(890), position: 0, duration: 200, rate: 1, playing: true) == .fade(1), "the fade is about to start")
        #expect(clock.step(now: start.addingTimeInterval(895), position: 0, duration: 200, rate: 1, playing: true) == .fade(0.5))
        #expect(clock.step(now: start.addingTimeInterval(899), position: 0, duration: 200, rate: 1, playing: true) == .fade(0.1))
        #expect(clock.step(now: start.addingTimeInterval(900), position: 0, duration: 200, rate: 1, playing: true) == .sleep)
        #expect(clock.mode == .off && clock.deadline == nil, "once asleep it is off: the next song isn't put to sleep too")
        #expect(clock.step(now: start.addingTimeInterval(960), position: 0, duration: 200, rate: 1, playing: true) == .nothing)
    }

    @Test func theTimerCountsOnWhileAPauseLasts() {
        var clock = SleepClock()
        clock.set(.after(minutes: 30), now: start)
        #expect(clock.step(now: start.addingTimeInterval(600), position: 5, duration: 200, rate: 1, playing: false) == .nothing)
        #expect(clock.remaining(now: start.addingTimeInterval(600)) == 1200)
        // It ran out while paused: nothing to pause, and it is off.
        #expect(clock.step(now: start.addingTimeInterval(1800), position: 5, duration: 200, rate: 1, playing: false) == .sleep)
        #expect(clock.mode == .off)
    }

    @Test func endOfSongPausesJustBeforeTheSongEndsAtAnySpeed() {
        var clock = SleepClock()
        clock.set(.endOfSong, now: start)
        #expect(clock.deadline == nil && clock.remaining(now: start) == nil)
        #expect(clock.step(now: start, position: 150, duration: 200, rate: 1, playing: true) == .nothing)
        #expect(clock.step(now: start, position: 199.5, duration: 200, rate: 1, playing: true) == .nothing)
        #expect(clock.step(now: start, position: 199.85, duration: 200, rate: 1, playing: true) == .sleep)
        clock.set(.endOfSong, now: start)
        // At double speed 0.3 s of song is 0.15 s of listening.
        #expect(clock.step(now: start, position: 199.7, duration: 200, rate: 2, playing: true) == .sleep)
    }

    @Test func endOfSongWaitsWhilePausedAndForASongWithALength() {
        var clock = SleepClock()
        clock.set(.endOfSong, now: start)
        #expect(clock.step(now: start, position: 199.9, duration: 200, rate: 1, playing: false) == .nothing)
        #expect(clock.step(now: start, position: 0, duration: 0, rate: 1, playing: true) == .nothing, "a song whose length isn't known yet")
        #expect(clock.mode == .endOfSong)
    }

    @Test func choosingAgainReplacesAndOffClears() {
        var clock = SleepClock()
        clock.set(.after(minutes: 60), now: start)
        clock.set(.endOfSong, now: start.addingTimeInterval(5))
        #expect(clock.mode == .endOfSong && clock.deadline == nil)
        clock.set(.after(minutes: 15), now: start.addingTimeInterval(10))
        #expect(clock.deadline == start.addingTimeInterval(910))
        clock.set(.off, now: start)
        #expect(clock.mode == .off && clock.deadline == nil)
    }

    @Test func theChoicesAreFiveLengthsAndTheEndOfTheSong() {
        #expect(SleepClock.minuteChoices == [15, 30, 45, 60, 90])
        var clock = SleepClock()
        clock.set(.after(minutes: 0), now: start)
        #expect(clock.mode == .off && clock.deadline == nil, "no length, no timer")
        clock.set(.after(minutes: -5), now: start)
        #expect(clock.mode == .off)
    }
}

@Suite struct ReplayGainPreamp {
    private let values = ReplayGain(trackGain: -6, trackPeak: 0.5, albumGain: -4, albumPeak: 0.6)

    @Test func thePreampMovesTheGainByItsAmountAsTheMacDoes() throws {
        let plain = try #require(PhoneReplayGain.applied(values, choice: .track))
        let up = try #require(PhoneReplayGain.applied(values, choice: .track, preamp: 3))
        #expect(plain.decibels == -6 && abs(up.decibels + 3) < 1e-9)
        let down = try #require(PhoneReplayGain.applied(values, choice: .track, preamp: -4))
        #expect(abs(down.decibels + 10) < 1e-9)
    }

    @Test func theMovedGainStillNeverPassesFullScale() throws {
        let tooMuch = ReplayGain(trackGain: 2, trackPeak: 0.9, albumGain: nil, albumPeak: nil)
        let held = try #require(PhoneReplayGain.applied(tooMuch, choice: .track, preamp: 6))
        #expect(held.heldByPeak && Double(held.scale) * 0.9 <= 1)
    }

    @Test func offAndASongWithNoValuesStayUntouchedWhateverThePreampIs() {
        #expect(PhoneReplayGain.applied(values, choice: .off, preamp: 6) == nil)
        #expect(PhoneReplayGain.applied(nil, choice: .track, preamp: 6) == nil)
    }

    @Test func aPreampThatCancelsTheGainIsNoChangeAtAll() {
        #expect(PhoneReplayGain.applied(values, choice: .track, preamp: 6) == nil, "-6 dB + 6 dB: nothing is done, and the song isn't called processed")
    }

    @Test func thePreampIsKeptInTheMacsRange() {
        #expect(PhoneReplayGain.preampRange == -12...6)
        #expect(PhoneReplayGain.clampedPreamp(30) == 6 && PhoneReplayGain.clampedPreamp(-30) == -12 && PhoneReplayGain.clampedPreamp(.nan) == 0)
    }
}

#if canImport(Network) && canImport(AVFAudio)
import AVFAudio
import VespertineRemoteClient

@Suite(.serialized) @MainActor struct SleepInThePlayback {
    private func play() async throws -> (PhonePlayback, AVAudioEngine) {
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!,
                                             maximumFrameCount: 4096)
        let playback = PhonePlayback(client: DemoSound.client(seconds: 30), player: PhonePlayer(engine: engine),
                                     cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("sleep-\(UUID())"))
        let track = TrackSummary(id: 3, title: "Song", artist: "Artist", album: "Album", albumKey: "a", duration: 30, trackNumber: 1, discNumber: 1,
                                 format: "FLAC · 24/96", artworkKey: nil, favorite: false)
        playback.play([track])
        var looks = 0
        while playback.player.state != .playing, looks < 500 { looks += 1; try await Task.sleep(for: .milliseconds(10)) }
        return (playback, engine)
    }

    @Test func theTimerPausesWhenItRunsOutAndFadesBefore() async throws {
        let (playback, _) = try await play()
        #expect(playback.player.state == .playing)
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        playback.now = { now }
        playback.setSleep(.after(minutes: 15))
        #expect(playback.sleepDeadline == now.addingTimeInterval(900))
        now.addTimeInterval(895)
        playback.tick()
        #expect(playback.player.state == .playing && abs(Double(playback.player.fade) - 0.5) < 0.01, "half way down the fade")
        now.addTimeInterval(5)
        playback.tick()
        #expect(playback.player.state == .paused && playback.player.fade == 1, "paused, and the volume is back for whenever it is played again")
        #expect(playback.sleepMode == .off && playback.sleepDeadline == nil)
    }

    @Test func cancellingTheTimerMidFadeBringsTheVolumeBack() async throws {
        let (playback, _) = try await play()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        playback.now = { now }
        playback.setSleep(.after(minutes: 15))
        now.addTimeInterval(897)
        playback.tick()
        #expect(playback.player.fade < 0.5)
        playback.setSleep(.off)
        #expect(playback.player.fade == 1 && playback.player.state == .playing)
    }

    @Test func theFadeIsHeardAndFullVolumeIsUntouched() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sleepfade-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 44_100.0, frames = 3 * 44_100
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                                                  AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let tone = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
            tone.frameLength = AVAudioFrameCount(frames)
            for c in 0..<2 { for i in 0..<frames { tone.floatChannelData![c][i] = Float(0.4 * sin(2 * Double.pi * 440 * Double(i) / rate)) } }
            try file.write(from: tone)
        }
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!, maximumFrameCount: 4096)
        let player = PhonePlayer(engine: engine)
        try player.load(url, format: StreamFormat(codec: "WAV", container: "wav", sampleRate: rate, bitDepth: 24, channels: 2, channelLabels: nil, lossless: true))
        try player.play()
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        func level() throws -> Float {
            // The mixer glides to a new volume: the first block after a change is let go.
            _ = try engine.renderOffline(4096, to: buffer)
            var peak: Float = 0
            for _ in 0..<3 {
                _ = try engine.renderOffline(4096, to: buffer)
                peak = max(peak, UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)).map(abs).max() ?? 0)
            }
            return peak
        }
        let full = try level()
        #expect(abs(full - 0.4) < 0.01 && player.isUntouchedPath)
        player.fade = 0.25
        #expect(abs(try level() / full - 0.25) < 0.02)
        #expect(player.fade == 0.25 && !player.isProcessing, "a fade lasts seconds: it is not said to be processing")
        player.fade = 1
        #expect(abs(try level() / full - 1) < 0.01)
        player.fade = 7
        #expect(abs(try level() / full - 1) < 0.01, "never louder than the song")
    }

    @Test func endOfSongPausesAtTheEnd() async throws {
        let (playback, engine) = try await play()
        playback.setSleep(.endOfSong)
        #expect(playback.sleepMode == .endOfSong && playback.sleepDeadline == nil)
        playback.tick()
        #expect(playback.player.state == .playing)
        // Seek to the last moments: it pauses there, once.
        try playback.player.seek(to: playback.duration - 0.1)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
        _ = try engine.renderOffline(512, to: buffer)
        playback.tick()
        #expect(playback.player.state == .paused && playback.sleepMode == .off)
    }
}
#endif
