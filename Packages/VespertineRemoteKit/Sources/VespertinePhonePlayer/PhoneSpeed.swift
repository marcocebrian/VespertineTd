//
// Vespertine: playback speed on the phone, as numbers. The range, the steps and the presets are the Mac's (Controls ›
// Slower, Faster, Normal Speed), so a speed means the same on both: 1 is as recorded and nothing is done to the samples,
// 0.5 is half speed, 2 is double. Plain Foundation, so the rules are tested anywhere.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public enum PhoneSpeed {
    public static let normal = 1.0
    public static let range: ClosedRange<Double> = 0.5...2
    /// One press of Slower or Faster.
    public static let step = 0.05
    /// A slider let go this near normal speed settles on it.
    public static let detent = 0.015

    /// A value in `range`; anything that isn't a number is normal speed.
    public static func clamped(_ speed: Double) -> Double {
        guard speed.isFinite else { return normal }
        return min(max(speed, range.lowerBound), range.upperBound)
    }

    /// Hundredths, so a value read back from storage is exactly the one shown (and 1 is exactly 1).
    public static func rounded(_ speed: Double) -> Double { (clamped(speed) * 100).rounded() / 100 }

    /// Normal speed when within the detent of it, else the value in hundredths.
    public static func snapped(_ speed: Double) -> Double {
        let value = rounded(speed)
        return abs(value - normal) <= detent ? normal : value
    }

    /// The nearest step of 0.05 (what a drag of the slider settles on, so it moves in the same steps as the buttons).
    public static func quantized(_ speed: Double) -> Double {
        rounded(normal + ((clamped(speed) - normal) / step).rounded() * step)
    }

    /// How far the pitch moves with the speed when it follows it, in semitones (negative: lower).
    public static func semitones(_ speed: Double) -> Double { 12 * log2(clamped(speed)) }

    /// The slider's scale: logarithmic, so half and double speed are equally far from normal. 0 is half speed, 1 is double.
    public static func position(of speed: Double) -> Double { (log2(clamped(speed)) + 1) / 2 }
    public static func speed(atPosition position: Double) -> Double {
        guard position.isFinite else { return normal }
        return clamped(pow(2, min(max(position, 0), 1) * 2 - 1))
    }

    public enum Action: Sendable { case slower, faster, normal }

    /// Whole steps of 0.05 from 1, so steps one way and back end exactly on 1. A value between steps (from the slider)
    /// moves to the next step in the direction pressed.
    public static func apply(_ action: Action, to speed: Double) -> Double {
        let exact = (clamped(speed) - normal) / step
        let next: Double
        switch action {
        case .normal: return normal
        case .slower: next = (exact - 1e-6).rounded(.up) - 1
        case .faster: next = (exact + 1e-6).rounded(.down) + 1
        }
        return rounded(normal + next * 5 / 100)
    }

    /// The presets beside the slider.
    public enum Preset: String, CaseIterable, Sendable, Identifiable {
        /// The slowed-down sound of slowed + reverb edits, without the reverb.
        case slowed
        /// A 45 played at 33 1/3: 100/135 of the speed.
        case fortyFiveAtThirtyThree
        /// A 33 1/3 played at 45: 135/100 of the speed.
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
    }
}

/// What the listener has asked the phone to do to the sound of what plays here. Everything starts neutral: nothing in the
/// signal path, no sample touched. Kept between launches by the app (`stored`).
public struct PhoneEffects: Equatable, Sendable, Codable {
    /// 1 = as recorded (`PhoneSpeed`).
    public var speed: Double {
        didSet { speed = PhoneSpeed.rounded(speed) }
    }
    /// With the speed away from 1, keep the pitch where it was recorded (time stretching) instead of letting it follow the
    /// speed as a turntable's does (resampling).
    public var keepsPitch: Bool
    /// -1 (all left) ... 0 (centered) ... 1 (all right), for the output the music plays to now (`PhoneBalance`).
    public var balance: Double {
        didSet { balance = PhoneBalance.clamped((balance * 100).rounded() / 100) }
    }

    public init(speed: Double = PhoneSpeed.normal, keepsPitch: Bool = false, balance: Double = 0) {
        self.speed = PhoneSpeed.rounded(speed)
        self.keepsPitch = keepsPitch
        self.balance = PhoneBalance.clamped((balance * 100).rounded() / 100)
    }

    /// The speed is normal: no speed unit is in the path.
    public var speedIsNeutral: Bool { speed == PhoneSpeed.normal }

    /// Nothing is asked for: no effect is in the path and nothing is turned down.
    public var isNeutral: Bool { speedIsNeutral && balance == 0 }

    private enum Keys: String, CodingKey { case speed, keepsPitch, balance }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        self.init(speed: try values.decodeIfPresent(Double.self, forKey: .speed) ?? PhoneSpeed.normal,
                  keepsPitch: try values.decodeIfPresent(Bool.self, forKey: .keepsPitch) ?? false,
                  balance: try values.decodeIfPresent(Double.self, forKey: .balance) ?? 0)
    }

    /// What was kept, or neutral for nothing (a first launch) or something unreadable.
    public init(stored: Data?) {
        self = stored.flatMap { try? JSONDecoder().decode(PhoneEffects.self, from: $0) } ?? PhoneEffects()
    }

    public var stored: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}
