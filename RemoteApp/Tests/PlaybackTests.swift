//
// Vespertine Remote: the Playback screen's words and what it keeps: speed is said the same way everywhere, kept between
// launches, put back by Reset, and told on the Output screen while it is applied.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertinePhonePlayer
import VespertineRemoteProtocol
@testable import VespertineRemote

@MainActor @Suite(.serialized) struct Playback {
    private static let key = "playbackEffectsOnThisDevice"

    private func signal() -> PhoneSignal {
        let format = StreamFormat(codec: "FLAC", container: "flac", sampleRate: 44_100, bitDepth: 16, channels: 2, channelLabels: nil, lossless: true)
        return PhoneSignal(stream: StreamDescriptor(stream: 1, kind: .original, byteSize: 10, format: format, frames: 10, tag: "t", chunkSize: 1), route: nil)
    }

    @Test func aSpeedIsSaidInTwoDecimalsWithATimesSign() {
        #expect(PlaybackWords.speed(0.85) == "0.85×")
        #expect(PlaybackWords.speed(1) == "1.00×")
        #expect(PlaybackWords.speed(1.3500001) == "1.35×")
        #expect(PlaybackWords.spokenSpeed(0.74) == "0.74 times speed")
    }

    @Test func everyPresetHasItsOwnName() {
        let names = PhoneSpeed.Preset.allCases.map(PlaybackWords.name)
        #expect(Set(names).count == names.count && names.allSatisfy { !$0.isEmpty })
        #expect(PlaybackWords.name(.normal) == "Normal Speed")
    }

    @Test func theRowInOutputSaysOffUntilSomethingIsOn() {
        #expect(PlaybackSummary.value(PhoneEffects()) == "Off")
        #expect(PlaybackSummary.value(PhoneEffects(speed: 0.85)) == "0.85×")
        #expect(PlaybackSummary.value(PhoneEffects(speed: 1, keepsPitch: true)) == "Off", "Keep Pitch alone changes nothing")
    }

    @Test func aChosenSpeedIsKeptAndResetPutsEverythingBack() throws {
        let target = PlayTarget.shared
        let before = target.effects
        defer { target.effects = before }
        target.effects = PhoneEffects()
        #expect(UserDefaults.standard.data(forKey: Self.key) == nil, "neutral keeps nothing: a fresh install and a reset look the same")
        target.effects = PhoneEffects(speed: 0.85, keepsPitch: true)
        let kept = try #require(UserDefaults.standard.data(forKey: Self.key))
        #expect(PhoneEffects(stored: kept) == PhoneEffects(speed: 0.85, keepsPitch: true))
        target.effects = PhoneEffects()
        #expect(UserDefaults.standard.data(forKey: Self.key) == nil)
    }

    @Test func theOutputScreenSaysTheSpeedAndWhatHappensToThePitchOnlyWhileItIsApplied() {
        var said = signal()
        #expect(PlayTarget.report(said, route: nil).contains { $0.label == "Speed" } == false)
        said.speed = 0.85
        said.processed = true
        let follows = PlayTarget.report(said, route: nil).first { $0.label == "Speed" }?.value
        #expect(follows == "0.85×, pitch follows speed")
        said.keepsPitch = true
        #expect(PlayTarget.report(said, route: nil).first { $0.label == "Speed" }?.value == "0.85×, pitch kept")
    }

    @Test func aSongWithSpeedAppliedIsNeverCalledUnprocessed() {
        var said = signal()
        said.speed = 1.2
        said.processed = true
        #expect(!said.untouched && !said.verifiedOnDAC)
        #expect(!PlayTarget.report(said, route: nil).contains { $0.label == "Original file" && $0.value == "No processing" })
    }

    // MARK: Balance

    private let speaker = PhoneRoute(name: "Speaker", portType: "Speaker", sampleRate: 48_000, channels: 2, spatial: false)
    private let dac = PhoneRoute(name: "K11", portType: "USBAudio", sampleRate: 192_000, channels: 2, spatial: false, uid: "usb-k11")

    @Test func theBalanceIsKeptByOutputAndNotWithTheRestOfThePlayback() throws {
        let target = PlayTarget.shared
        let before = target.effects, memory = target.balances
        defer {
            target.effects = before
            for route in [speaker, dac] { target.follow(route); target.effects.balance = memory.value(for: route) }
        }
        target.follow(speaker)
        target.effects.balance = 0
        target.effects.speed = 1
        #expect(UserDefaults.standard.data(forKey: Self.key) == nil, "a balance alone is not part of what is kept with the speed")
        target.effects.speed = 0.9
        let kept = try #require(UserDefaults.standard.data(forKey: Self.key))
        #expect(PhoneEffects(stored: kept).balance == 0)
        target.effects.speed = 1
        // Another output has its own, and the first comes back with it.
        target.follow(dac)
        #expect(target.effects.balance == 0, "an output never seen is centered")
    }

    @Test func theSummarySaysWhatIsOnInOneLine() {
        #expect(PlaybackSummary.value(PhoneEffects(balance: -0.2)).contains("20"))
        let both = PlaybackSummary.value(PhoneEffects(speed: 0.85, balance: 0.35))
        #expect(both.hasPrefix("0.85×, ") && both.contains("35"))
    }

    @Test func theOutputScreenSaysTheBalanceOnlyWhileItIsApplied() {
        var said = signal()
        #expect(!PlayTarget.report(said, route: nil).contains { $0.label == "Balance" })
        said.balance = -0.2
        said.processed = true
        #expect(PlayTarget.report(said, route: nil).first { $0.label == "Balance" }?.value == MacSoundSection.caption(-0.2))
        #expect(!said.untouched)
    }
}
