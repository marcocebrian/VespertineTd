//
// Vespertine: TIDAL (unofficial, beta). An MPEG-DASH manifest (MPD, ISO/IEC 23009-1) as TIDAL sends it for hi-res FLAC and
// Dolby Atmos: one audio representation, an initialization segment, and media segments named by a SegmentTemplate, counted by
// a SegmentTimeline or by a fixed duration. Read with a strict, bounded parser: no document type, no entities, no content
// protection (a protected stream is refused, never worked around), and only the template identifiers the standard defines.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

public struct DASHManifest: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public var url: URL
        /// Where it starts and how long it lasts, in `timescale` units.
        public var start: Int64
        public var duration: Int64
    }

    public var mimeType: String
    /// "flac", "ec-3", "mp4a.40.2" and the like.
    public var codecs: String
    public var representationID: String?
    public var bandwidth: Int?
    public var sampleRate: Int?
    public var timescale: Int64
    /// The whole presentation, when the manifest says.
    public var duration: TimeInterval?
    public var initialization: URL
    public var segments: [Segment]

    /// The segments' total length in `timescale` units: for audio whose timescale is its sample rate, the number of samples.
    public var totalDuration: Int64 { segments.reduce(0) { $0 + $1.duration } }
}

public enum DASHRefusal: Error, Sendable, Equatable {
    /// Not an MPD this reads: malformed XML, a document type or entities, too big, or missing what it needs.
    case unreadable
    /// The manifest protects its stream (ContentProtection): refused.
    case protected
    /// A template names something other than $Number$, $Time$, $RepresentationID$, $Bandwidth$ or $$, or formats one in a way
    /// the standard doesn't.
    case unknownTemplate(String)
    /// Segments addressed some way other than a SegmentTemplate (SegmentList, SegmentBase), or more than one representation.
    case unsupportedLayout
    /// A segment's address is not https (or http to this Mac, for the tests' fake).
    case insecureAddress
}

public enum DASHManifestParser {
    /// A manifest is a few kilobytes; anything this big is not one.
    static let maximumSize = 1 << 20
    /// More segments than a song of many hours has.
    static let maximumSegments = 100_000

    /// Reads an MPD. `allowsLoopbackHTTP`: whether a segment may be fetched by http from this Mac (the tests' fake TIDAL).
    public static func parse(_ data: Data, allowsLoopbackHTTP: Bool = false) throws -> DASHManifest {
        guard data.count <= maximumSize else { throw DASHRefusal.unreadable }
        // A document type or an entity is never part of a manifest TIDAL sends, and a parser that expands them can be made to
        // read anything: refused before parsing.
        if let text = String(data: data, encoding: .utf8) {
            let upper = text.uppercased()
            if upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY") { throw DASHRefusal.unreadable }
        } else {
            throw DASHRefusal.unreadable
        }
        let reader = MPDReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = reader
        guard parser.parse(), reader.failure == nil else { throw reader.failure ?? DASHRefusal.unreadable }
        return try reader.manifest(allowsLoopbackHTTP: allowsLoopbackHTTP)
    }

    /// Fills in a SegmentTemplate's identifiers (ISO/IEC 23009-1, 5.3.9.4.4): $Number$, $Time$, $RepresentationID$ and
    /// $Bandwidth$, the first two optionally with a width ("$Number%05d$"), and $$ for a dollar sign.
    public static func expand(_ template: String, number: Int64, time: Int64, representationID: String?, bandwidth: Int?) throws -> String {
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "$") {
            output += rest[..<open]
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "$") else { throw DASHRefusal.unknownTemplate(template) }
            let name = rest[after..<close]
            rest = rest[rest.index(after: close)...]
            if name.isEmpty {
                output += "$"
                continue
            }
            let (identifier, width) = try split(name, template)
            switch identifier {
            case "Number": output += padded(number, width)
            case "Time": output += padded(time, width)
            case "RepresentationID":
                guard width == nil, let representationID else { throw DASHRefusal.unknownTemplate(template) }
                output += representationID
            case "Bandwidth":
                guard let bandwidth else { throw DASHRefusal.unknownTemplate(template) }
                output += padded(Int64(bandwidth), width)
            default:
                throw DASHRefusal.unknownTemplate(template)
            }
        }
        return output + rest
    }

    /// "Number%05d" is ("Number", 5); "Number" is ("Number", nil). Only "%0<width>d" or "%d" is a format.
    private static func split(_ name: Substring, _ template: String) throws -> (Substring, Int?) {
        guard let percent = name.firstIndex(of: "%") else { return (name, nil) }
        let identifier = name[..<percent]
        var format = name[name.index(after: percent)...]
        guard format.hasSuffix("d") else { throw DASHRefusal.unknownTemplate(template) }
        format = format.dropLast()
        if format.isEmpty { return (identifier, nil) }
        guard format.first == "0", let width = Int(format.dropFirst()), (1...20).contains(width), format.allSatisfy(\.isNumber) else {
            throw DASHRefusal.unknownTemplate(template)
        }
        return (identifier, width)
    }

    private static func padded(_ value: Int64, _ width: Int?) -> String {
        let text = String(value)
        guard let width, text.count < width else { return text }
        return String(repeating: "0", count: width - text.count) + text
    }

    /// An ISO 8601 duration as MPDs write it ("PT3M5.123S", "P1DT2H"), in seconds.
    public static func seconds(_ text: String) -> TimeInterval? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        guard rest.first == "P" else { return nil }
        rest = rest.dropFirst()
        var total: TimeInterval = 0
        var inTime = false
        var number = ""
        var any = false
        for character in rest {
            switch character {
            case "T": inTime = true
            case "0"..."9", ".": number.append(character)
            case "D", "H", "M", "S", "Y", "W":
                guard let value = Double(number) else { return nil }
                number = ""
                any = true
                switch (character, inTime) {
                case ("Y", false): total += value * 365 * 86_400
                case ("M", false): total += value * 30 * 86_400
                case ("W", false): total += value * 7 * 86_400
                case ("D", false): total += value * 86_400
                case ("H", true): total += value * 3_600
                case ("M", true): total += value * 60
                case ("S", true): total += value
                default: return nil
                }
            default: return nil
            }
        }
        return any && number.isEmpty ? total : nil
    }
}

/// Collects what the parser meets. One period, one audio representation.
private final class MPDReader: NSObject, XMLParserDelegate {
    var failure: DASHRefusal?
    private var stack: [String] = []
    private var text = ""

    private var mediaDuration: TimeInterval?
    private var baseURLs: [Int: String] = [:]
    private var adaptationMime: String?
    private var adaptationCodecs: String?
    private var representations = 0
    private var representation: [String: String] = [:]
    private var template: [String: String] = [:]
    private var timeline: [(t: Int64?, d: Int64, r: Int64)] = []
    private var sawTemplate = false
    /// The BaseURL in force where the SegmentTemplate is: each level's taken against the one around it.
    private var templateBase: URL?

    private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let element = local(name)
        stack.append(element)
        text = ""
        switch element {
        case "MPD":
            mediaDuration = attributes["mediaPresentationDuration"].flatMap(DASHManifestParser.seconds)
        case "AdaptationSet":
            if let type = attributes["contentType"], type != "audio" { return }
            adaptationMime = attributes["mimeType"]
            adaptationCodecs = attributes["codecs"]
        case "Representation":
            representations += 1
            representation = attributes
        case "SegmentTemplate":
            sawTemplate = true
            templateBase = currentBase()
            // A representation's own template overrides the adaptation set's, attribute by attribute.
            for (key, value) in attributes { template[key] = value }
        case "S":
            guard let d = attributes["d"].flatMap(Int64.init), d > 0 else { fail(.unreadable, parser); return }
            let r = attributes["r"].flatMap(Int64.init) ?? 0
            // A negative repeat ("until the next S or the period's end") is not something TIDAL's static manifests have.
            guard r >= 0 else { fail(.unsupportedLayout, parser); return }
            timeline.append((attributes["t"].flatMap(Int64.init), d, r))
        case "ContentProtection":
            fail(.protected, parser)
        case "SegmentList", "SegmentBase":
            fail(.unsupportedLayout, parser)
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
        if text.count > 8192 { fail(.unreadable, parser) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let element = local(name)
        if element == "BaseURL" {
            let depth = stack.count - 1
            baseURLs[depth] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !stack.isEmpty { stack.removeLast() }
        // A BaseURL belongs to the element that holds it: forget the ones of elements that have ended.
        baseURLs = baseURLs.filter { $0.key <= stack.count }
        text = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        if failure == nil { failure = .unreadable }
    }

    private func fail(_ refusal: DASHRefusal, _ parser: XMLParser) {
        if failure == nil { failure = refusal }
        parser.abortParsing()
    }

    /// The BaseURLs open now, from the outermost in, each taken against the one before; nil when none makes an absolute address.
    private func currentBase() -> URL? {
        var base: URL?
        for (_, text) in baseURLs.sorted(by: { $0.key < $1.key }) {
            guard let url = URL(string: text, relativeTo: base)?.absoluteURL else { continue }
            base = url
        }
        return base?.scheme == nil ? nil : base
    }

    private func resolve(_ address: String, allowsLoopbackHTTP: Bool) throws -> URL {
        var url = URL(string: address)
        if url?.scheme == nil {
            // Relative: against the BaseURL in force where the template is, which must make an absolute address.
            url = templateBase.flatMap { URL(string: address, relativeTo: $0)?.absoluteURL }
        }
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { throw DASHRefusal.unreadable }
        if scheme == "https" { return url }
        if scheme == "http", allowsLoopbackHTTP, host == "127.0.0.1" || host == "::1" || host == "localhost" { return url }
        throw DASHRefusal.insecureAddress
    }

    func manifest(allowsLoopbackHTTP: Bool) throws -> DASHManifest {
        guard representations == 1 else { throw representations == 0 ? DASHRefusal.unreadable : DASHRefusal.unsupportedLayout }
        guard sawTemplate, let media = template["media"], let initialization = template["initialization"] else { throw DASHRefusal.unsupportedLayout }
        let mime = representation["mimeType"] ?? adaptationMime ?? "audio/mp4"
        guard let codecs = representation["codecs"] ?? adaptationCodecs, !codecs.isEmpty else { throw DASHRefusal.unreadable }
        let id = representation["id"]
        let bandwidth = representation["bandwidth"].flatMap(Int.init)
        let timescale = template["timescale"].flatMap(Int64.init) ?? 1
        guard timescale > 0 else { throw DASHRefusal.unreadable }
        let startNumber = template["startNumber"].flatMap(Int64.init) ?? 1

        // The segments' times: from the timeline, or every `duration` until the presentation ends.
        var spans: [(start: Int64, duration: Int64)] = []
        if !timeline.isEmpty {
            var time: Int64 = 0
            for entry in timeline {
                if let t = entry.t { time = t }
                for _ in 0...entry.r {
                    guard spans.count < DASHManifestParser.maximumSegments else { throw DASHRefusal.unreadable }
                    spans.append((time, entry.d))
                    time += entry.d
                }
            }
        } else if let each = template["duration"].flatMap(Int64.init), each > 0, let total = mediaDuration, total > 0 {
            let whole = Int64((total * Double(timescale)).rounded())
            var time: Int64 = 0
            while time < whole {
                guard spans.count < DASHManifestParser.maximumSegments else { throw DASHRefusal.unreadable }
                spans.append((time, min(each, whole - time)))
                time += each
            }
        } else {
            throw DASHRefusal.unsupportedLayout
        }
        guard !spans.isEmpty else { throw DASHRefusal.unreadable }

        let initAddress = try DASHManifestParser.expand(initialization, number: startNumber, time: 0, representationID: id, bandwidth: bandwidth)
        var segments: [DASHManifest.Segment] = []
        segments.reserveCapacity(spans.count)
        for (index, span) in spans.enumerated() {
            let address = try DASHManifestParser.expand(media, number: startNumber + Int64(index), time: span.start, representationID: id, bandwidth: bandwidth)
            segments.append(.init(url: try resolve(address, allowsLoopbackHTTP: allowsLoopbackHTTP), start: span.start, duration: span.duration))
        }
        return DASHManifest(mimeType: mime, codecs: codecs, representationID: id, bandwidth: bandwidth,
                            sampleRate: representation["audioSamplingRate"].flatMap(Int.init), timescale: timescale,
                            duration: mediaDuration, initialization: try resolve(initAddress, allowsLoopbackHTTP: allowsLoopbackHTTP),
                            segments: segments)
    }
}
