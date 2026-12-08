//
// Vespertine: crossfade on the phone. Off, songs join as they always did, sample for sample; on, the end of a song and the start
// of the next are blended with equal power over the chosen seconds, except where the songs belong together (an album's own order),
// where they differ in rate or channels, or where the audio is DoP.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if canImport(AVFAudio)
import AVFAudio
import Foundation
import Testing
import VespertineRemoteProtocol
@testable import VespertinePhonePlayer

@Suite struct CrossfadeRules {
    private func track(_ album: String, disc: Int, number: Int) -> TrackSummary {
        TrackSummary(id: Int64(disc * 100 + number), title: "T\(number)", artist: "A", album: album, albumKey: album, duration: 200, trackNumber: number, discNumber: disc,
                     format: "FLAC", artworkKey: nil, favorite: false)
    }

    @Test func anAlbumsOwnOrderPlaysGaplessAsOnTheMac() {
        #expect(PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 3), to: track("x", disc: 1, number: 4)))
        #expect(PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 12), to: track("x", disc: 2, number: 1)), "the next disc's first song")
    }

    @Test func otherPairsAreBlended() {
        #expect(!PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 3), to: track("x", disc: 1, number: 7)), "skipping ahead in an album")
        #expect(!PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 3), to: track("y", disc: 1, number: 4)), "another album")
        #expect(!PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 4), to: track("x", disc: 1, number: 3)), "backwards")
        #expect(!PhoneCrossfade.isAlbumJoin(from: track("x", disc: 1, number: 12), to: track("x", disc: 2, number: 2)))
    }

    @Test func theLengthIsOneToTwelveSecondsAndZeroIsOff() {
        #expect(PhoneCrossfade.range == 1...12 && PhoneCrossfade.defaultSeconds == 6)
        #expect(PhoneCrossfade.clamped(0) == 0 && PhoneCrossfade.clamped(-3) == 0 && PhoneCrossfade.clamped(.nan) == 0, "off stays off")
        #expect(PhoneCrossfade.clamped(0.4) == 1 && PhoneCrossfade.clamped(30) == 12 && PhoneCrossfade.clamped(6) == 6)
    }

    @Test func theCurvesKeepTheSamePowerAllTheWay() {
        for step in 0...20 {
            let t = Double(step) / 20
            let gains = PhoneCrossfade.gains(at: t)
            #expect(abs(gains.out * gains.out + gains.in * gains.in - 1) < 1e-12)
        }
        #expect(PhoneCrossfade.gains(at: 0).out == 1 && PhoneCrossfade.gains(at: 0).in == 0)
        #expect(abs(PhoneCrossfade.gains(at: 1).out) < 1e-12 && PhoneCrossfade.gains(at: 1).in == 1)
    }
}

private func format(rate: Double = 44_100, channels: Int = 2) -> StreamFormat {
    StreamFormat(codec: "WAV", container: "wav", sampleRate: rate, bitDepth: 24, channels: channels, channelLabels: nil, lossless: true)
}

private func makeFile(hz: Double, seconds: Double, rate: Double = 44_100, channels: Int = 2) throws -> (url: URL, samples: [Float]) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phonexfade-\(UUID()).wav")
    let frames = Int(seconds * rate)
    let samples = (0..<frames).map { Float(0.4 * sin(2 * Double.pi * hz * Double($0) / rate)) }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                   AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    do {
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<channels { for i in 0..<frames { buffer.floatChannelData![c][i] = samples[i] } }
        try file.write(from: buffer)
    }
    return (url, samples)
}

@MainActor private func offlineEngine(rate: Double = 44_100) throws -> AVAudioEngine {
    let engine = AVAudioEngine()
    try engine.enableManualRenderingMode(.offline, format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!, maximumFrameCount: 4096)
    return engine
}

@MainActor private func render(_ engine: AVAudioEngine, frames: Int) throws -> [Float] {
    let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
    var out: [Float] = []
    var left = frames
    while left > 0 {
        guard try engine.renderOffline(AVAudioFrameCount(min(left, 4096)), to: buffer) == .success else { break }
        out.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        left -= Int(buffer.frameLength)
    }
    return out
}

@MainActor private func wait(until condition: () -> Bool) async throws {
    var looks = 0
    while !condition() {
        if looks == 500 { Issue.record("the condition never held"); return }
        looks += 1
        try await Task.sleep(for: .milliseconds(10))
    }
}

private func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))) }

/// The ids the player said were scheduled next, filled as they arrive.
@MainActor private final class Seen { var ids: [String] = [] }

@Suite(.serialized) @MainActor struct CrossfadeInThePlayer {
    private let rate = 44_100

    /// Plays `first` then `second` with the given crossfade and returns what comes out, as long as both songs less the overlap.
    private func play(first: URL, second: URL, seconds: Double, blends: Bool = true, passthroughSecond: Bool = false, secondFormat: StreamFormat? = nil,
                      expecting frames: Int, decoded: Double? = nil) async throws -> (out: [Float], player: PhonePlayer, scheduled: Seen) {
        let player = PhonePlayer(engine: try offlineEngine())
        // The second song is opened while the first is only begun, as it is in use; then everything is decoded at once.
        player.scheduleAhead = 0.5
        player.crossfade = seconds
        let scheduled = Seen()
        player.onScheduledNext = { scheduled.ids.append($0) }
        player.start(.init(id: "a", source: try FileByteSource(url: first), format: format()), playing: false)
        player.setFollowing(.init(id: "b", source: try FileByteSource(url: second), format: secondFormat ?? format(), passthrough: passthroughSecond, crossfadeIn: blends))
        try await wait { player.nextIsOpen }
        player.scheduleAhead = 60
        player.decodeMore()
        try player.play()
        // Everything is decoded before any of it is heard: the join is made on the decoding side.
        let ready = decoded ?? Double(frames) / Double(rate)
        try await wait { player.decodedAhead > ready - 0.02 }
        player.settle()
        let out = try render(player.testEngine, frames: frames)
        return (out, player, scheduled)
    }

    @Test func offTheNextSongFollowsSampleForSampleAsBefore() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 2), (b, sb) = try makeFile(hz: 883, seconds: 2)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 0, expecting: sa.count + sb.count)
        #expect(result.out.count == sa.count + sb.count)
        #expect(zip(result.out, sa + sb).map { abs($0 - $1) }.max()! < 1e-6)
    }

    @Test func theSongsOverlapByTheChosenSecondsSoTheWholeIsShorter() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 4), (b, sb) = try makeFile(hz: 883, seconds: 4)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let overlap = 1 * rate
        let result = try await play(first: a, second: b, seconds: 1, expecting: sa.count + sb.count - overlap)
        let out = result.out
        #expect(out.count == sa.count + sb.count - overlap)
        // Before the overlap: the first song as it is. After it: the second from where its first second ended.
        #expect(zip(out[0..<(sa.count - overlap)], sa[0..<(sa.count - overlap)]).map { abs($0 - $1) }.max()! < 1e-6)
        let tail = sa.count
        #expect(zip(out[tail..<out.count], sb[overlap..<sb.count]).map { abs($0 - $1) }.max()! < 1e-6)
        #expect(zip(out[(sa.count - overlap)..<sa.count], sa[(sa.count - overlap)..<sa.count]).map { abs($0 - $1) }.max()! > 0.05, "inside the overlap it is not the first song alone")
        try await wait { result.scheduled.ids == ["b"] }
    }

    @Test func insideTheOverlapTheFirstFadesOutAndTheSecondInAtEqualPower() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 4), (b, sb) = try makeFile(hz: 883, seconds: 4)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let overlap = 1 * rate
        let result = try await play(first: a, second: b, seconds: 1, expecting: sa.count + sb.count - overlap)
        let start = sa.count - overlap
        // Every sample inside is the two songs' own times their gains.
        var worst: Float = 0
        for i in stride(from: 0, to: overlap, by: 97) {
            let gains = PhoneCrossfade.gains(at: Double(i) / Double(overlap))
            let expected = Float(gains.out) * sa[start + i] + Float(gains.in) * sb[i]
            worst = max(worst, abs(result.out[start + i] - expected))
        }
        #expect(worst < 1e-5)
        // The middle sounds as loud as the ends (two unrelated tones at equal power).
        let mid = rms(result.out[(start + overlap / 2 - 4_000)..<(start + overlap / 2 + 4_000)])
        #expect(abs(mid / rms(sa[0..<8_000]) - 1) < 0.12)
    }

    @Test func theSecondSongIsTheOneBeingHeardFromTheStartOfTheOverlap() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 4), (b, sb) = try makeFile(hz: 883, seconds: 5)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 2, expecting: sa.count - 2 * rate + rate, decoded: Double(sa.count + sb.count) / Double(rate) - 2)
        result.player.tick()
        #expect(result.player.currentID == "b" && abs(result.player.duration - 5) < 0.01)
        #expect(abs(result.player.position - 1) < 0.15, "a second into the overlap is a second into the second song")
    }

    @Test func aSongThatIsNotMarkedToBlendInJoinsGapless() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 2), (b, sb) = try makeFile(hz: 883, seconds: 2)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 1, blends: false, expecting: sa.count + sb.count)
        #expect(zip(result.out, sa + sb).map { abs($0 - $1) }.max()! < 1e-6, "an album's own order: no overlap")
    }

    @Test func aSongAtAnotherRateIsNotBlended() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 1)
        let (b, _) = try makeFile(hz: 880, seconds: 1, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 1, secondFormat: format(rate: 48_000), expecting: sa.count + 20_000, decoded: 1)
        #expect(result.scheduled.ids.isEmpty, "it finishes and the next starts as a new song")
    }

    @Test func dsdSentAsDoPIsNeverBlended() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 1), (b, sb) = try makeFile(hz: 883, seconds: 1)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 1, passthroughSecond: true, expecting: sa.count + 10_000, decoded: 1)
        #expect(result.scheduled.ids.isEmpty)
        _ = sb
    }

    @Test func aSongTooShortForTheOverlapIsJoinedGapless() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 3), (b, sb) = try makeFile(hz: 883, seconds: 1.5)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let result = try await play(first: a, second: b, seconds: 1, expecting: sa.count + sb.count)
        #expect(result.out.count == sa.count + sb.count, "1.5 s is not more than twice the overlap: no blend")
        #expect(zip(result.out, sa + sb).map { abs($0 - $1) }.max()! < 1e-6)
    }

    @Test func seekingIntoTheOverlapJoinsGapless() async throws {
        let (a, sa) = try makeFile(hz: 440, seconds: 4), (b, sb) = try makeFile(hz: 883, seconds: 2)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        let player = PhonePlayer(engine: try offlineEngine())
        player.scheduleAhead = 0.5
        player.crossfade = 2
        player.start(.init(id: "a", source: try FileByteSource(url: a), format: format()), playing: false)
        player.setFollowing(.init(id: "b", source: try FileByteSource(url: b), format: format(), crossfadeIn: true))
        try await wait { player.nextIsOpen }
        player.scheduleAhead = 60
        try player.seek(to: 3.0)
        player.decodeMore()
        try player.play()
        player.settle()
        let out = try render(player.testEngine, frames: rate + sb.count)
        // From 3.0 s there is one second of the first song left, then the second whole: nothing blended.
        #expect(zip(out[0..<rate], sa[(3 * rate)..<(4 * rate)]).map { abs($0 - $1) }.max()! < 1e-6)
        #expect(zip(out[rate..<out.count], sb).map { abs($0 - $1) }.max()! < 1e-6)
    }
}

#if canImport(Network)
import VespertineRemoteClient

@Suite(.serialized) @MainActor struct CrossfadeInThePlayback {
    @Test func theSettingReachesThePlayerAndStaysOffUntilAsked() {
        let playback = PhonePlayback(client: DemoSound.client(seconds: 2), player: PhonePlayer(engine: AVAudioEngine()),
                                     cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("xfade-\(UUID())"))
        #expect(playback.crossfade == 0 && playback.player.crossfade == 0)
        playback.crossfade = 6
        #expect(playback.player.crossfade == 6)
        playback.crossfade = 0
        #expect(playback.player.crossfade == 0)
    }
}
#endif
#endif
