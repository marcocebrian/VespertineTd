//
// Vespertine: the equalizer on the phone, as data. A preset is a preamp and up to 20 bands (peak, shelves, low-pass,
// high-pass), as the Mac's; one can be read from AutoEQ or Equalizer APO text, and a ten-band graphic one is there to edit by
// hand. Presets live in a book, and each output (a speaker, headphones, each DAC) picks the one it plays with. Plain
// Foundation, so the rules are tested anywhere.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public struct PhoneEQBand: Equatable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case peak, lowShelf, highShelf, lowPass, highPass
    }

    public static let defaultQ = 0.707

    public var kind: Kind
    /// Hertz.
    public var frequency: Double
    /// Decibels (ignored by the pass filters).
    public var gain: Double
    public var q: Double

    public init(kind: Kind, frequency: Double, gain: Double, q: Double = PhoneEQBand.defaultQ) {
        self.kind = kind
        self.frequency = frequency
        self.gain = gain
        self.q = q
    }

    /// The band within what the engine takes: 20 Hz to 20 kHz, 24 dB either way, Q 0.1 to 20. Anything that isn't a number
    /// comes out flat.
    public var limited: PhoneEQBand {
        func fit(_ value: Double, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        return PhoneEQBand(kind: kind, frequency: fit(frequency, 20...20_000, or: 1000), gain: fit(gain, -24...24, or: 0),
                           q: fit(q, 0.1...20, or: Self.defaultQ))
    }

    /// The width the engine's parametric filter is told, in octaves.
    public var octaves: Double { 2 * asinh(1 / (2 * max(q, 0.1))) / log(2) }

    /// This band boosts (a pass filter doesn't).
    var boost: Double { kind == .lowPass || kind == .highPass ? 0 : max(0, gain) }
    /// A gain at 0 dB does nothing for a peak or a shelf.
    var isNeutral: Bool { (kind == .peak || kind == .lowShelf || kind == .highShelf) && gain == 0 }
}

public struct PhoneEQPreset: Equatable, Sendable, Codable, Identifiable {
    public static let maxBands = 20
    public static let graphicID = "graphic"
    public static let graphicFrequencies: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    public var id: String
    public var name: String
    /// Decibels, applied before the bands (usually negative: room for the boosts).
    public var preamp: Double
    public var bands: [PhoneEQBand]

    public init(id: String = UUID().uuidString, name: String, preamp: Double, bands: [PhoneEQBand]) {
        self.id = id
        self.name = name
        self.preamp = preamp.isFinite ? min(max(preamp, -24), 24) : 0
        self.bands = Array(bands.prefix(Self.maxBands)).map(\.limited)
    }

    /// The ten-band one to edit by hand, flat.
    public static func graphic(name: String = "Graphic") -> PhoneEQPreset {
        PhoneEQPreset(id: graphicID, name: name, preamp: 0, bands: graphicFrequencies.map { PhoneEQBand(kind: .peak, frequency: $0, gain: 0, q: 1.41) })
    }

    /// Reads AutoEQ's `ParametricEQ.txt` or an Equalizer APO configuration: `Preamp: -6.2 dB` and lines such as
    /// `Filter 1: ON PK Fc 105 Hz Gain 4.5 dB Q 0.70`. Filters marked OFF are left out, a line that isn't one is skipped,
    /// and a missing Q is a default. nil when there is no filter at all.
    public init?(parsing text: String, name: String) {
        var preamp = 0.0
        var bands: [PhoneEQBand] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.lowercased().replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let head = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let tokens = line[line.index(after: colon)...].split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if head == "preamp" {
                if let value = tokens.first.flatMap(Double.init) { preamp = value }
                continue
            }
            guard head.hasPrefix("filter"), tokens.first == "on" else { continue }
            func number(after key: String) -> Double? {
                guard let at = tokens.firstIndex(of: key), tokens.indices.contains(at + 1) else { return nil }
                return Double(tokens[at + 1])
            }
            guard tokens.count > 1, let frequency = number(after: "fc") else { continue }
            let kind: PhoneEQBand.Kind
            switch tokens[1] {
            case "pk", "peq", "pk:": kind = .peak
            case "ls", "lsc": kind = .lowShelf
            case "hs", "hsc": kind = .highShelf
            case "lp", "lpq": kind = .lowPass
            case "hp", "hpq": kind = .highPass
            default: continue
            }
            bands.append(PhoneEQBand(kind: kind, frequency: frequency, gain: number(after: "gain") ?? 0, q: number(after: "q") ?? PhoneEQBand.defaultQ))
        }
        guard !bands.isEmpty else { return nil }
        self.init(name: name, preamp: preamp, bands: bands)
    }

    /// Changes nothing: no preamp and every band at 0 dB (a pass filter always does something).
    public var isFlat: Bool { preamp == 0 && bands.allSatisfy(\.isNeutral) }

    /// How many decibels the loudest boost can take a peak past full scale: the biggest boost plus the preamp, or 0.
    public var clippingRisk: Double { max(0, (bands.map(\.boost).max() ?? 0) + preamp) }
}

/// The presets, and which one each output plays with. Only presets made by importing are kept in `presets`; the graphic one
/// is always there.
public struct PhoneEQBook: Equatable, Sendable, Codable {
    public private(set) var presets: [PhoneEQPreset] = []
    public private(set) var graphic: PhoneEQPreset = .graphic()
    /// Output (`PhoneRoute.settingsKey`) to preset id.
    public private(set) var choices: [String: String] = [:]

    public init() {}

    public init(stored: Data?) {
        self = stored.flatMap { try? JSONDecoder().decode(PhoneEQBook.self, from: $0) } ?? PhoneEQBook()
    }

    public var stored: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    public func preset(_ id: String) -> PhoneEQPreset? {
        id == PhoneEQPreset.graphicID ? graphic : presets.first { $0.id == id }
    }

    /// Adds a preset and returns its id.
    @discardableResult
    public mutating func add(_ preset: PhoneEQPreset) -> String {
        var made = preset
        if made.id == PhoneEQPreset.graphicID || presets.contains(where: { $0.id == made.id }) { made.id = UUID().uuidString }
        presets.append(made)
        return made.id
    }

    public mutating func setGraphic(_ preset: PhoneEQPreset) {
        var made = preset
        made.id = PhoneEQPreset.graphicID
        graphic = made
    }

    /// Removes an imported preset; every output that played with it plays flat.
    public mutating func remove(_ id: String) {
        presets.removeAll { $0.id == id }
        choices = choices.filter { $0.value != id }
    }

    /// `id` nil: flat.
    public mutating func choose(_ id: String?, for route: PhoneRoute?) {
        guard let route else { return }
        choices[route.settingsKey] = id
    }

    public func chosenID(for route: PhoneRoute?) -> String? {
        guard let route, let id = choices[route.settingsKey], preset(id) != nil else { return nil }
        return id
    }

    public func chosen(for route: PhoneRoute?) -> PhoneEQPreset? { chosenID(for: route).flatMap(preset) }
}
