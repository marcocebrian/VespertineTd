//
// Vespertine: left/right balance on the phone, as numbers. The law is the Mac's: only the far side is turned down (a quarter
// cosine: -3 dB half way, silence at the end), the near side stays at exactly 1, so the center changes nothing. Plain
// Foundation, so the rules are tested anywhere.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public enum PhoneBalance {
    /// One press of Balance Left or Right, and one step of the slider: 5 points of 100.
    public static let step = 0.05
    /// A slider let go this near the center settles on it.
    public static let detent = 0.03

    /// A value in -1...1: -1 all left, 0 centered, 1 all right. Anything that isn't a number is the center.
    public static func clamped(_ balance: Double) -> Double {
        guard balance.isFinite else { return 0 }
        return min(max(balance, -1), 1)
    }

    /// The level of each channel.
    public static func gains(_ balance: Double) -> (left: Double, right: Double) {
        let b = clamped(balance)
        if b == 0 { return (1, 1) }
        let far = abs(b) == 1 ? 0 : cos(abs(b) * .pi / 2)
        return b > 0 ? (far, 1) : (1, far)
    }

    /// What to give the mixer's `pan` (which turns the far side down linearly, `1 - |pan|`) so that the far side comes out
    /// at the Mac's law.
    public static func pan(for balance: Double) -> Float {
        let b = clamped(balance)
        if b == 0 { return 0 }
        let far = gains(b)
        let pan = 1 - (b > 0 ? far.left : far.right)
        return Float(b > 0 ? pan : -pan)
    }

    /// The center when within the detent of it, else the value.
    public static func settled(_ balance: Double) -> Double {
        let b = clamped(balance)
        return abs(b) <= detent ? 0 : b
    }

    /// The nearest whole step of 5 points (what a drag settles on, so it moves in the buttons' steps).
    public static func quantized(_ balance: Double) -> Double {
        ((clamped(balance) / step).rounded() * step * 100).rounded() / 100
    }

    public enum Action: Sendable { case left, right, center }

    /// Whole steps of 5 points, so twenty presses one way and twenty back end exactly on the center.
    public static func apply(_ action: Action, to balance: Double) -> Double {
        let steps = (clamped(balance) / step).rounded()
        let next: Double
        switch action {
        case .center: return 0
        case .left: next = steps - 1
        case .right: next = steps + 1
        }
        return min(max(next * 5, -100), 100) / 100
    }
}

/// The balance each output was left at: a speaker, headphones and each DAC have a balance of their own, and a new one starts
/// centered. Only what is off center is kept.
public struct BalanceByOutput: Equatable, Sendable, Codable {
    public private(set) var values: [String: Double] = [:]

    public init() {}

    public init(stored: Data?) {
        self = stored.flatMap { try? JSONDecoder().decode(BalanceByOutput.self, from: $0) } ?? BalanceByOutput()
    }

    public var stored: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    public func value(for route: PhoneRoute?) -> Double {
        guard let route else { return 0 }
        return values[route.settingsKey].map(PhoneBalance.clamped) ?? 0
    }

    public mutating func set(_ balance: Double, for route: PhoneRoute?) {
        guard let route else { return }
        let value = PhoneBalance.clamped(balance)
        if value == 0 { values[route.settingsKey] = nil } else { values[route.settingsKey] = value }
    }

    public mutating func clear() { values = [:] }
}

extension PhoneRoute {
    /// What a setting kept for this output is kept under: iOS's own identifier for it, or its kind when iOS gives none.
    public var settingsKey: String { uid ?? portType }
}
