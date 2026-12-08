//
// Vespertine: the sleep timer on the phone, as a clock with no player in it. It is told what time it is and where the song
// is, and says what to do: nothing, turn the volume down to this much, or go to sleep (pause). Off until asked, never kept
// between launches, and off again once it has put the music to sleep.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public enum PhoneSleep: Equatable, Hashable, Sendable {
    case off
    /// Pause after this many minutes, fading the last seconds.
    case after(minutes: Int)
    /// Pause when the song playing now ends.
    case endOfSong
}

public struct SleepClock: Equatable, Sendable {
    public static let minuteChoices = [15, 30, 45, 60, 90]
    /// The last seconds of a timer, over which the volume goes down to nothing.
    public static let fadeSeconds = 10.0
    /// A song ending is acted on this many seconds (of listening) before its end.
    static let endMargin = 0.2

    public enum Step: Equatable, Sendable {
        case nothing
        /// The volume's fraction, 0...1.
        case fade(Double)
        case sleep
    }

    public private(set) var mode: PhoneSleep = .off
    public private(set) var deadline: Date?

    public init() {}

    public mutating func set(_ new: PhoneSleep, now: Date) {
        switch new {
        case .off:
            mode = .off
            deadline = nil
        case .after(let minutes):
            guard minutes > 0 else { return set(.off, now: now) }
            mode = new
            deadline = now.addingTimeInterval(Double(minutes) * 60)
        case .endOfSong:
            mode = new
            deadline = nil
        }
    }

    /// Seconds left of a timer by length; nil for the others.
    public func remaining(now: Date) -> Double? { deadline.map { max(0, $0.timeIntervalSince(now)) } }

    /// What to do now. `rate`: seconds of song per second heard (the playback speed).
    public mutating func step(now: Date, position: Double, duration: Double, rate: Double, playing: Bool) -> Step {
        switch mode {
        case .off:
            return .nothing
        case .after:
            let left = remaining(now: now) ?? 0
            if left <= 0 {
                set(.off, now: now)
                return .sleep
            }
            return left <= Self.fadeSeconds ? .fade(left / Self.fadeSeconds) : .nothing
        case .endOfSong:
            guard playing, duration > 0 else { return .nothing }
            let left = (duration - position) / max(rate, 0.01)
            guard left <= Self.endMargin else { return .nothing }
            set(.off, now: now)
            return .sleep
        }
    }
}
