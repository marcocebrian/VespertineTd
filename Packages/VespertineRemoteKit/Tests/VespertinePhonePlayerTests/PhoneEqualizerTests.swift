//
// Vespertine: the equalizer on the phone. Presets of up to 20 bands and a preamp, read from AutoEQ and Equalizer APO text, a
// ten-band one to edit by hand; off, nothing is in the path; a preset is chosen per output; never on DoP.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if canImport(AVFAudio)
import AVFAudio
import Foundation
import Testing
@testable import VespertinePhonePlayer
import VespertineRemoteProtocol

@Suite struct EqualizerRules {
    private let autoEQ = """
    Preamp: -6.2 dB
    Filter 1: ON LSC Fc 105 Hz Gain 4.5 dB Q 0.70
    Filter 2: ON PK Fc 1500 Hz Gain -3.1 dB Q 2.00
    Filter 3: OFF PK Fc 3000 Hz Gain 9 dB Q 1.00
    Filter 4: ON HSC Fc 10000 Hz Gain -2 dB Q 0.7
    Filter 5: ON HP Fc 20 Hz
    Filter 6: ON LP Fc 18000 Hz
    """

    @Test func anAutoEQFileGivesItsPreampAndTheFiltersThatAreOn() throws {
        let preset = try #require(PhoneEQPreset(parsing: autoEQ, name: "Headphones"))
        #expect(preset.name == "Headphones" && preset.preamp == -6.2)
        #expect(preset.bands.map(\.kind) == [.lowShelf, .peak, .highShelf, .highPass, .lowPass], "the one marked OFF is left out")
        #expect(preset.bands[0] == PhoneEQBand(kind: .lowShelf, frequency: 105, gain: 4.5, q: 0.7))
        #expect(preset.bands[1] == PhoneEQBand(kind: .peak, frequency: 1500, gain: -3.1, q: 2))
    }

    @Test func aTextWithNoFilterIsNotAPreset() {
        #expect(PhoneEQPreset(parsing: "Preamp: -3 dB\n", name: "x") == nil)
        #expect(PhoneEQPreset(parsing: "hello", name: "x") == nil)
        #expect(PhoneEQPreset(parsing: "", name: "x") == nil)
    }

    @Test func tolerantOfCaseCommasWindowsLineEndsAndMissingQ() throws {
        let text = "preamp: -2,5 db\r\nfilter 1: on pk fc 1000,5 hz gain 3 db q 1\r\nFilter 2: ON PK Fc 2000 Hz Gain 1 dB\r\nnonsense line\r\n"
        let preset = try #require(PhoneEQPreset(parsing: text, name: "x"))
        #expect(preset.preamp == -2.5)
        #expect(preset.bands.count == 2 && preset.bands[0].frequency == 1000.5)
        #expect(preset.bands[1].q == PhoneEQBand.defaultQ, "no Q: a sensible default, not a failure")
    }

    @Test func bandsAreKeptWithinWhatTheEngineTakesAndTheMacsTwenty() throws {
        var lines = ["Preamp: 0 dB"]
        for index in 0..<30 { lines.append("Filter \(index): ON PK Fc \(100 + index * 100) Hz Gain 1 dB Q 1") }
        lines.append("Filter 99: ON PK Fc 99999 Hz Gain 50 dB Q 0")
        let preset = try #require(PhoneEQPreset(parsing: lines.joined(separator: "\n"), name: "x"))
        #expect(preset.bands.count == PhoneEQPreset.maxBands && PhoneEQPreset.maxBands == 20)
        let hot = PhoneEQBand(kind: .peak, frequency: 99_999, gain: 50, q: 0).limited
        #expect(hot.frequency <= 20_000 && hot.gain == 24 && hot.q >= 0.1)
    }

    @Test func theBandwidthIsInOctavesAsTheEngineWantsIt() {
        // Q = 1.4142 is one octave; Q 1 is about 1.39 octaves.
        #expect(abs(PhoneEQBand(kind: .peak, frequency: 1000, gain: 3, q: 2.0.squareRoot()).octaves - 1) < 0.01)
        #expect(abs(PhoneEQBand(kind: .peak, frequency: 1000, gain: 3, q: 1).octaves - 1.3885) < 0.01)
    }

    @Test func theGraphicOneHasTenBandsAndStartsFlat() {
        let graphic = PhoneEQPreset.graphic()
        #expect(graphic.bands.count == 10 && graphic.bands.allSatisfy { $0.gain == 0 && $0.kind == .peak } && graphic.preamp == 0)
        #expect(graphic.bands.map(\.frequency) == [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(graphic.isFlat)
        var tilted = graphic
        tilted.bands[0].gain = 3
        #expect(!tilted.isFlat)
    }

    @Test func theLoudestBoostSaysHowMuchRoomThePreampShouldLeave() {
        var preset = PhoneEQPreset.graphic()
        #expect(preset.clippingRisk == 0)
        preset.bands[3].gain = 5
        preset.bands[4].gain = 2
        #expect(preset.clippingRisk == 5, "5 dB of boost with no preamp: the peaks can pass full scale by that much")
        preset.preamp = -6
        #expect(preset.clippingRisk == 0)
    }

    @Test func presetsAreKeptByIdAndEachOutputPicksOne() throws {
        var book = PhoneEQBook()
        let a = book.add(PhoneEQPreset(parsing: "Filter 1: ON PK Fc 1000 Hz Gain 3 dB Q 1", name: "A")!)
        let b = book.add(PhoneEQPreset(parsing: "Filter 1: ON PK Fc 2000 Hz Gain 3 dB Q 1", name: "B")!)
        #expect(a != b && book.presets.count == 2 && book.preset(a)?.name == "A")
        let speaker = PhoneRoute(name: "Speaker", portType: "Speaker", sampleRate: 48_000, channels: 2, spatial: false)
        let dac = PhoneRoute(name: "K11", portType: "USBAudio", sampleRate: 192_000, channels: 2, spatial: false, uid: "k11")
        book.choose(a, for: speaker)
        book.choose(b, for: dac)
        #expect(book.chosen(for: speaker)?.name == "A" && book.chosen(for: dac)?.name == "B")
        #expect(book.chosen(for: nil) == nil && book.chosen(for: PhoneRoute(name: "Pods", portType: "BluetoothA2DPOutput", sampleRate: 48_000, channels: 2, spatial: true)) == nil, "an output never seen plays flat")
        book.remove(a)
        #expect(book.chosen(for: speaker) == nil && book.presets.count == 1, "a removed preset is off for every output that had it")
        let again = try JSONDecoder().decode(PhoneEQBook.self, from: JSONEncoder().encode(book))
        #expect(again == book)
        #expect(PhoneEQBook(stored: nil).presets.isEmpty && PhoneEQBook(stored: Data("x".utf8)).presets.isEmpty)
    }

    @Test func theGraphicPresetIsAlwaysThereToEdit() {
        let book = PhoneEQBook()
        #expect(book.graphic.bands.count == 10 && book.graphic.id == PhoneEQPreset.graphicID)
        var edited = book
        var graphic = edited.graphic
        graphic.bands[2].gain = 4
        edited.setGraphic(graphic)
        #expect(edited.graphic.bands[2].gain == 4 && edited.presets.isEmpty, "it is not one of the imported ones")
        #expect(edited.preset(PhoneEQPreset.graphicID)?.bands[2].gain == 4)
    }
}

private func stereo() -> StreamFormat {
    StreamFormat(codec: "WAV", container: "wav", sampleRate: 44_100, bitDepth: 24, channels: 2, channelLabels: nil, lossless: true)
}

private func makeFile(hz: Double, seconds: Double = 1, rate: Double = 44_100, amplitude: Double = 0.2) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phoneeq-\(UUID()).wav")
    let frames = Int(seconds * rate)
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                   AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 { for i in 0..<frames { buffer.floatChannelData![c][i] = Float(amplitude * sin(2 * Double.pi * hz * Double(i) / rate)) } }
    try file.write(from: buffer)
    return url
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

private func decibels(_ x: ArraySlice<Float>, against reference: Double) -> Double {
    20 * log10(sqrt(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))) / reference)
}

@Suite(.serialized) @MainActor struct EqualizerInThePlayer {
    private let tone = 0.2 / 2.0.squareRoot()

    /// Plays a tone at `hz` through `preset` and returns how many dB the middle of the song is against the tone as it is.
    private func gain(at hz: Double, through preset: PhoneEQPreset?, effects: PhoneEffects = PhoneEffects()) throws -> (db: Double, player: PhonePlayer) {
        let url = try makeFile(hz: hz)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.equalizer = preset
        player.effects = effects
        try player.play()
        let out = try render(player.testEngine, frames: 44_100)
        return (decibels(out[0][12_000..<40_000], against: tone), player)
    }

    private func peak(_ hz: Double, _ gain: Double, q: Double = 1.4) -> PhoneEQPreset {
        PhoneEQPreset(id: "p", name: "p", preamp: 0, bands: [PhoneEQBand(kind: .peak, frequency: hz, gain: gain, q: q)])
    }

    @Test func offNothingIsInThePathAndTheSamplesAreUntouched() throws {
        let url = try makeFile(hz: 440, seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        #expect(player.equalizer == nil && !player.equalizerApplies && player.isUntouchedPath)
        try player.play()
        let heard = try render(player.testEngine, frames: 20_000)
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let worst = (0..<20_000).map { abs(heard[0][$0] - buffer.floatChannelData![0][$0]) }.max()!
        #expect(worst < 1e-6)
        #expect(!player.testEngine.attachedNodes.contains { $0 is AVAudioUnitEQ }, "a player that never used it has none in its engine")
    }

    @Test func aPeakBoostsItsOwnFrequencyByItsGainAndLeavesFarAwayAlone() throws {
        let boosted = try gain(at: 1000, through: peak(1000, 6))
        #expect(abs(boosted.db - 6) < 0.6)
        #expect(boosted.player.equalizerApplies && boosted.player.isProcessing && !boosted.player.isUntouchedPath)
        let far = try gain(at: 100, through: peak(4000, 6))
        #expect(abs(far.db) < 0.4)
    }

    @Test func theNegativePreampLowersEverythingByItsAmount() throws {
        let preset = PhoneEQPreset(id: "p", name: "p", preamp: -6, bands: [PhoneEQBand(kind: .peak, frequency: 3000, gain: 0, q: 1)])
        #expect(abs(try gain(at: 500, through: preset).db + 6) < 0.3)
    }

    @Test func aLowPassTakesTheHighToneDownAndKeepsTheLowOne() throws {
        let preset = PhoneEQPreset(id: "p", name: "p", preamp: 0, bands: [PhoneEQBand(kind: .lowPass, frequency: 500, gain: 0, q: 0.707)])
        #expect(try gain(at: 5000, through: preset).db < -18)
        #expect(abs(try gain(at: 100, through: preset).db) < 1)
    }

    @Test func aFlatPresetIsTheSameAsOff() throws {
        let flat = PhoneEQPreset.graphic()
        let heard = try gain(at: 1000, through: flat)
        #expect(!heard.player.equalizerApplies && heard.player.isUntouchedPath, "all bands at 0 dB and no preamp changes nothing: it isn't said to")
    }

    @Test func changingThePresetWhilePlayingCarriesOnFromTheSamePlace() throws {
        let url = try makeFile(hz: 440, seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        try player.play()
        _ = try render(player.testEngine, frames: 22_050)
        let before = player.position
        player.equalizer = peak(440, 6)
        #expect(player.state == .playing && abs(player.position - before) < 0.1)
        let out = try render(player.testEngine, frames: 30_000)
        #expect(decibels(out[0][12_000..<28_000], against: tone) > 4.5)
        player.equalizer = nil
        #expect(!player.equalizerApplies && abs(player.position - before) < 0.8)
    }

    @Test func editingABandOfThePresetInUseIsHeardAtOnceWithoutReconnecting() throws {
        let url = try makeFile(hz: 1000, seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine())
        try player.load(url, format: stereo())
        player.equalizer = peak(1000, 3)
        try player.play()
        _ = try render(player.testEngine, frames: 22_050)
        let before = player.position
        player.equalizer = peak(1000, -6)
        #expect(abs(player.position - before) < 0.05)
        let out = try render(player.testEngine, frames: 30_000)
        #expect(decibels(out[0][14_000..<28_000], against: tone) < -4.5)
    }

    @Test func itWorksWithSpeedAndBalanceAtOnce() throws {
        let heard = try gain(at: 1000, through: peak(1000, 6), effects: PhoneEffects(speed: 1, keepsPitch: false, balance: 0.5))
        #expect(heard.player.equalizerApplies && heard.player.balanceApplies)
        #expect(abs(heard.db - (6 - 3.01)) < 0.8, "the left side: boosted 6 dB, then turned down 3 dB by the balance")
    }

    @Test func dsdSentAsDoPNeverGoesThroughIt() throws {
        let url = try makeFile(hz: 1000, seconds: 0.3, rate: 176_400)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = PhonePlayer(engine: try offlineEngine(rate: 176_400))
        player.equalizer = peak(1000, 12)
        player.start(.init(id: "dop", source: try FileByteSource(url: url), format: StreamFormat(codec: "WAV", container: "wav", sampleRate: 176_400, bitDepth: 24, channels: 2, channelLabels: nil, lossless: true), passthrough: true), playing: true)
        player.settle()
        #expect(!player.equalizerApplies && !player.isProcessing)
        #expect(!player.testEngine.attachedNodes.contains { $0 is AVAudioUnitEQ })
    }
}
#endif
