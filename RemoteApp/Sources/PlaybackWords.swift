//
// Vespertine Remote: the words for what the Playback screen changes (speed so far), in one place so the Now Playing chip, the
// Output report and the screen itself say a value the same way.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import VespertinePhonePlayer

nonisolated enum PlaybackWords {
    /// "0.85×": how many times as fast as recorded.
    static func speed(_ speed: Double) -> String {
        let value = PhoneSpeed.rounded(speed).formatted(.number.precision(.fractionLength(2)))
        return String(localized: "\(value)×", comment: "Playback speed: how many times as fast as recorded, e.g. 0.85×.")
    }

    /// "0.85 times speed", as VoiceOver reads it.
    static func spokenSpeed(_ speed: Double) -> String {
        let value = PhoneSpeed.rounded(speed).formatted(.number.precision(.fractionLength(2)))
        return String(localized: "\(value) times speed", comment: "Playback speed as VoiceOver reads it, e.g. 0.85 times speed.")
    }

    static func name(_ preset: PhoneSpeed.Preset) -> String {
        switch preset {
        case .slowed: String(localized: "Slowed", comment: "Playback speed preset: the slowed-down sound of slowed songs online (0.85×).")
        case .fortyFiveAtThirtyThree: String(localized: "45 at 33⅓", comment: "Playback speed preset: a 45 rpm record played at 33⅓ rpm. Keep the numbers.")
        case .thirtyThreeAtFortyFive: String(localized: "33⅓ at 45", comment: "Playback speed preset: a 33⅓ rpm record played at 45 rpm. Keep the numbers.")
        case .normal: String(localized: "Normal Speed", comment: "Playback speed preset and Controls menu item: back to the speed it was recorded at.")
        }
    }

    /// The preset's name: the one to edit by hand has a name of ours (translated), an imported one is what it was called.
    static func name(_ preset: PhoneEQPreset) -> String {
        preset.id == PhoneEQPreset.graphicID ? String(localized: "Graphic", comment: "Name of the ten-band equalizer the listener edits by hand on the iPhone's Playback screen (a graphic equalizer).") : preset.name
    }

    /// "31 Hz", "1 kHz", "16 kHz": a band's centre.
    static func frequency(_ hertz: Double) -> String {
        hertz >= 1000 ? (hertz / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz" : hertz.formatted(.number.precision(.fractionLength(0))) + " Hz"
    }

    /// "+3.5 dB": a gain with its sign.
    static func gain(_ decibels: Double) -> String {
        (decibels > 0 ? "+" : decibels < 0 ? "−" : "") + abs(decibels).formatted(.number.precision(.fractionLength(0...1))) + " dB"
    }
}
