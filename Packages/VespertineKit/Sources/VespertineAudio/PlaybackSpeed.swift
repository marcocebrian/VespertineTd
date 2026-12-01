//
// Vespertine: playback speed (varispeed). Faster or slower with the pitch moving along, as a turntable at the wrong speed
// plays: the range, the steps of the Controls menu, the presets, the words for a value, and the streams it can't touch.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CVespertineRT
import Foundation

/// One number for the whole player: 1 = as recorded (and nothing is done to the samples), 0.5 = half speed, an octave
/// down; 2 = double speed, an octave up.
public enum PlaybackSpeed {
    public static let normal = 1.0
    public static let range: ClosedRange<Double> = NRT_SPEED_MIN...NRT_SPEED_MAX
    /// One step of the Controls menu and of the slider's keys.
    public static let step = 0.05
    /// The slider settles on 1 when it is let go this near it.
    public static let detent = 0.015
    /// A change glides there at this many times speed per second (0.85 to 1 in about 40 ms), as a platter's motor would,
    /// so a drag never clicks.
    public static let glidePerSecond = 4.0

    /// A value in `range`; anything that isn't a number is 1.
    public static func clamped(_ speed: Double) -> Double {
        guard speed.isFinite else { return normal }
        return min(max(speed, range.lowerBound), range.upperBound)
    }

    /// Hundredths, so a value read back from settings is exactly the one shown (and 1 is exactly 1).
    public static func rounded(_ speed: Double) -> Double { (clamped(speed) * 100).rounded() / 100 }

    /// 1 when within the detent of it, else the value (to hundredths).
    public static func snapped(_ speed: Double) -> Double {
        let s = rounded(speed)
        return abs(s - normal) <= detent ? normal : s
    }

    /// Semitones the pitch moves at `speed` (negative: lower).
    public static func semitones(_ speed: Double) -> Double { 12 * log2(clamped(speed)) }

    /// "1.00×", "0.85×": shown beside the control and in the signal path.
    public static func caption(_ speed: Double) -> String {
        let value = rounded(speed).formatted(.number.precision(.fractionLength(2)))
        return String(localized: "\(value)×", comment: "Playback speed: how many times as fast as recorded, e.g. 0.85×.")
    }

    /// Spoken by VoiceOver: "0.85 times speed".
    public static func spoken(_ speed: Double) -> String {
        let value = rounded(speed).formatted(.number.precision(.fractionLength(2)))
        return String(localized: "\(value) times speed", comment: "Playback speed as VoiceOver reads it, e.g. 0.85 times speed.")
    }

    /// The pitch change in words: "Pitch −2.8 semitones", nothing at 1.
    public static func pitchCaption(_ speed: Double) -> String? {
        let st = semitones(rounded(speed))
        guard abs(st) >= 0.05 else { return nil }
        let value = st.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
        return String(localized: "Pitch \(value) semitones", comment: "How far the pitch moves with the playback speed, e.g. Pitch -2.8 semitones.")
    }

    /// The presets beside the slider.
    public enum Preset: String, CaseIterable, Sendable, Identifiable {
        /// The slowed-down sound of slowed + reverb edits, without the reverb.
        case slowed
        /// A 45 played at 33⅓: 100/135 of the speed.
        case fortyFiveAtThirtyThree
        /// A 33⅓ played at 45: 135/100 of the speed.
        case thirtyThreeAtFortyFive
        case normal

        public var id: String { rawValue }

        public var speed: Double {
            switch self {
            case .slowed: 0.85
            case .fortyFiveAtThirtyThree: 100.0 / 135.0
            case .thirtyThreeAtFortyFive: 135.0 / 100.0
            case .normal: 1
            }
        }

        public var name: String {
            switch self {
            case .slowed: String(localized: "Slowed", comment: "Playback speed preset: the slowed-down sound of slowed songs online (0.85×).")
            case .fortyFiveAtThirtyThree: String(localized: "45 at 33⅓", comment: "Playback speed preset: a 45 rpm record played at 33⅓ rpm. Keep the numbers.")
            case .thirtyThreeAtFortyFive: String(localized: "33⅓ at 45", comment: "Playback speed preset: a 33⅓ rpm record played at 45 rpm. Keep the numbers.")
            case .normal: String(localized: "Normal Speed", comment: "Playback speed preset and Controls menu item: back to the speed it was recorded at.")
            }
        }
    }
}

/// Slower, Faster and Normal Speed in the Controls menu.
public enum PlaybackSpeedControls {
    public enum Action: Sendable { case slower, faster, normal }

    /// Whole steps of 0.05 from 1, so steps one way and back end exactly on 1. A value between steps (from the slider)
    /// moves to the next step in the direction pressed.
    public static func apply(_ action: Action, to speed: Double) -> Double {
        let exact = (PlaybackSpeed.clamped(speed) - 1) / PlaybackSpeed.step
        let next: Double
        switch action {
        case .normal: return PlaybackSpeed.normal
        case .slower: next = (exact - 1e-6).rounded(.up) - 1
        case .faster: next = (exact + 1e-6).rounded(.down) + 1
        }
        return PlaybackSpeed.rounded(1 + next * 5 / 100)
    }
}

/// Why a speed that is set is not applied to the stream playing.
public enum SpeedBypass: String, Sendable, Hashable, CaseIterable {
    /// DoP and bitstream words can't be interpolated without destroying them.
    case passthrough
    /// macOS renders the track itself (Dolby Atmos).
    case systemRenderer
    /// An AirPlay receiver or a network player: sent the music by its own path, as recorded.
    case networkOutput

    public static func reason(for plan: OutputPlan) -> SpeedBypass? {
        plan.isPassthrough ? .passthrough : nil
    }

    public var explanation: String {
        switch self {
        case .passthrough: String(localized: "Not available for DoP or bitstream output", comment: "Why the balance control is disabled.")
        case .systemRenderer: String(localized: "Not available while macOS renders Dolby Atmos", comment: "Why the playback speed control has no effect on this song.")
        case .networkOutput: String(localized: "Not available on AirPlay or network players", comment: "Why the playback speed control has no effect on this output.")
        }
    }
}

extension EngineSettings {
    /// The speed chosen; nil = 1 (or nothing usable stored).
    public var chosenSpeed: Double? {
        let speed = PlaybackSpeed.rounded(playbackSpeed)
        return speed == PlaybackSpeed.normal ? nil : speed
    }

    /// The speed applied to a stream with this plan; nil = 1 (none chosen, or the stream can't take it).
    public func appliedSpeed(plan: OutputPlan) -> Double? {
        SpeedBypass.reason(for: plan) == nil ? chosenSpeed : nil
    }
}
