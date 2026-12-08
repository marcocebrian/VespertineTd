//
// Vespertine: TIDAL (unofficial, beta). Asking TIDAL how to play one song. TIDAL answers a tier at a time
// (tracks/<id>/playbackinfopostpaywall) with a manifest: one file at one address ("BTS"), or MPEG-DASH segments (hi-res FLAC,
// Atmos). The resolver asks for the listener's ceiling first, within what the sign-in allows, and one tier down at a time
// while a tier is refused or sent in a form Vespertine won't play: encrypted, or a manifest it can't read. A preview is
// refused outright, and nothing protected is ever worked around. What arrived is said exactly: the tier, the codec, the
// depth and the rate.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineStreaming

/// How TIDAL will send one song.
public struct TidalStream: Sendable, Equatable {
    public enum Delivery: Sendable, Equatable {
        /// One file at one address.
        case file(URL)
        /// MPEG-DASH segments of fragmented MP4.
        case dash(DASHManifest)
    }

    public var trackID: String
    /// The tier TIDAL sent, which may be below the one asked for.
    public var tier: TidalTier
    /// The tier asked for first.
    public var asked: TidalTier
    /// "flac", "mp4a.40.2", "ec-3", "ac-4" and the like, as TIDAL names it.
    public var codec: String
    public var isAtmos: Bool
    public var bitDepth: Int?
    public var sampleRate: Int?
    public var delivery: Delivery
    public var trackGain: Double?
    public var trackPeak: Double?
    public var albumGain: Double?
    public var albumPeak: Double?
    /// The song has a Dolby Atmos mix that didn't play, and why (this is its stereo version).
    public var atmosMix: StreamDelivery.AtmosMix? = nil

    public var isFLAC: Bool { codec.lowercased() == "flac" }

    /// The extension of the file the engine reads: "flac" for FLAC (DASH FLAC is rewrapped into a plain FLAC file), "m4a"
    /// for AAC and for the Dolby formats, whose fragmented MP4 the system's player reads as it is.
    public var fileExtension: String { isFLAC ? "flac" : "m4a" }

    /// FLAC that arrives in DASH segments and is rewrapped into a plain FLAC file, frame for frame.
    public var isRewrapped: Bool {
        if case .dash = delivery { isFLAC } else { false }
    }
}

struct TidalStreamResolver: Sendable {
    let client: TidalClient
    /// Whether a stream may come by http from this Mac (the tests' fake TIDAL only).
    let allowsLoopbackHTTP: Bool

    /// Why one tier's answer can't be played: whether asking one tier down may help.
    enum TierProblem: Error, Equatable {
        case protected
        case unreadable
        case refused(TidalRefusal)
    }

    /// Asks for `ceiling`'s tier (or `limit`'s, when the sign-in allows less), then one tier down at a time while a tier is
    /// refused, protected or unreadable. A preview, a song TIDAL doesn't have here, a sign-in TIDAL turns down and a request
    /// to wait end it at once.
    func resolve(_ trackID: String, ceiling: StreamQuality, limit: StreamQuality? = nil, _ priority: RequestPriority = .playback) async throws -> TidalStream {
        guard TidalID.isNumeric(trackID) else { throw StreamingError.malformedAnswer }
        let first = min(TidalTier(ceiling), limit.map(TidalTier.init) ?? .hiResLossless)
        var tier = first
        var problems: [TierProblem] = []
        while true {
            do {
                return try await ask(trackID, tier, first: first, priority)
            } catch let problem as TierProblem {
                problems.append(problem)
                guard let lower = tier.lower else { throw Self.verdict(problems) }
                tier = lower
            }
        }
    }

    /// Asks again for exactly `tier`, with no step down: a song whose addresses expired keeps its format.
    func resolve(_ trackID: String, exactly tier: TidalTier, _ priority: RequestPriority = .playback) async throws -> TidalStream {
        guard TidalID.isNumeric(trackID) else { throw StreamingError.malformedAnswer }
        do {
            return try await ask(trackID, tier, first: tier, priority)
        } catch let problem as TierProblem {
            throw Self.verdict([problem])
        }
    }

    private func ask(_ trackID: String, _ tier: TidalTier, first: TidalTier, _ priority: RequestPriority) async throws -> TidalStream {
        let data: Data
        do {
            data = try await client.data(.get, "tracks/\(trackID)/playbackinfopostpaywall",
                                         [("audioquality", tier.rawValue), ("playbackmode", "STREAM"), ("assetpresentation", "FULL")], priority)
        } catch let refusal as TidalRefusal {
            // Not here at all, or the sign-in itself: no lower tier changes that.
            if refusal.status == 404 { throw StreamingError.notStreamable(service: Tidal.name) }
            if refusal.isTokenProblem { throw StreamingError.signedOut }
            if refusal.status >= 500 { throw refusal.asStreamingError }
            throw TierProblem.refused(refusal)
        }
        var stream = try Self.read(data, trackID: trackID, asked: first, allowsLoopbackHTTP: allowsLoopbackHTTP)
        // Asked for the first tier and answered with a lower one: that is the best TIDAL has of this song (a Lossless album
        // asked for at Max), not a tier it refused, so the signal path doesn't call it a step down.
        if tier == first, stream.tier < first { stream.asked = stream.tier }
        return stream
    }

    /// What to tell the listener when no tier could be played.
    static func verdict(_ problems: [TierProblem]) -> StreamingError {
        if problems.contains(.protected) { return .protectedStream(service: Tidal.name) }
        for problem in problems.reversed() {
            if case .refused(let refusal) = problem {
                if refusal.status == 401 || refusal.status == 403 { return .notStreamable(service: Tidal.name) }
                return refusal.asStreamingError
            }
        }
        return .malformedAnswer
    }

    // MARK: Reading an answer

    /// Reads one playback answer. Throws `TierProblem` for what a lower tier may not have, `StreamingError` for the rest.
    static func read(_ data: Data, trackID: String, asked: TidalTier, allowsLoopbackHTTP: Bool) throws -> TidalStream {
        let answer = try TidalJSON.object(data)
        let presentation = TidalJSON.string(answer["assetPresentation"])?.uppercased()
        guard presentation == nil || presentation == "FULL" else { throw StreamingError.previewOnly(service: Tidal.name) }
        guard let tier = TidalTier(api: TidalJSON.string(answer["audioQuality"])),
              let manifestText = TidalJSON.string(answer["manifest"]), let manifest = Data(base64Encoded: manifestText, options: .ignoreUnknownCharacters) else {
            throw TierProblem.unreadable
        }
        let mode = TidalJSON.string(answer["audioMode"])?.uppercased()
        var stream = TidalStream(trackID: trackID, tier: tier, asked: asked, codec: "", isAtmos: mode == "DOLBY_ATMOS",
                                 bitDepth: TidalJSON.int(answer["bitDepth"]), sampleRate: TidalJSON.int(answer["sampleRate"]),
                                 delivery: .file(URL(string: "about:blank")!),
                                 trackGain: TidalJSON.double(answer["trackReplayGain"]), trackPeak: TidalJSON.double(answer["trackPeakAmplitude"]),
                                 albumGain: TidalJSON.double(answer["albumReplayGain"]), albumPeak: TidalJSON.double(answer["albumPeakAmplitude"]))
        switch TidalJSON.string(answer["manifestMimeType"])?.lowercased() {
        case "application/vnd.tidal.bts":
            let bts = try TidalJSON.object(manifest)
            let encryption = TidalJSON.string(bts["encryptionType"])?.uppercased() ?? "NONE"
            guard encryption == "NONE", TidalJSON.string(bts["keyId"]) == nil else { throw TierProblem.protected }
            let urls = (bts["urls"] as? [Any] ?? []).compactMap { TidalJSON.string($0).flatMap(URL.init(string:)) }
            guard let url = urls.first(where: { secure($0, allowsLoopbackHTTP: allowsLoopbackHTTP) }) else { throw TierProblem.unreadable }
            let mime = TidalJSON.string(bts["mimeType"])?.lowercased() ?? ""
            stream.codec = TidalJSON.string(bts["codecs"])?.lowercased() ?? (mime == "audio/flac" ? "flac" : "")
            guard !stream.codec.isEmpty else { throw TierProblem.unreadable }
            stream.delivery = .file(url)
        case "application/dash+xml":
            let mpd: DASHManifest
            do {
                mpd = try DASHManifestParser.parse(manifest, allowsLoopbackHTTP: allowsLoopbackHTTP)
            } catch DASHRefusal.protected {
                throw TierProblem.protected
            } catch {
                throw TierProblem.unreadable
            }
            stream.codec = mpd.codecs.lowercased()
            stream.sampleRate = stream.sampleRate ?? mpd.sampleRate
            stream.delivery = .dash(mpd)
        default:
            throw TierProblem.unreadable
        }
        stream.codec = normalized(stream.codec)
        if stream.isFLAC {
            if stream.bitDepth == nil { stream.bitDepth = tier == .lossless ? 16 : nil }
            if stream.sampleRate == nil, tier == .lossless { stream.sampleRate = 44_100 }
        } else {
            // A lossy or Dolby stream has no bit depth worth showing.
            stream.bitDepth = nil
        }
        return stream
    }

    /// TIDAL's names for the same codec, made one.
    static func normalized(_ codec: String) -> String {
        switch codec.lowercased() {
        case "eac3", "e-ac-3", "ec-3": "ec-3"
        case "aac", "mp4a.40.2", "mp4a.40.5", "mp4a.40.29": codec.lowercased() == "aac" ? "mp4a.40.2" : codec.lowercased()
        case let other: other
        }
    }

    static func secure(_ url: URL, allowsLoopbackHTTP: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && allowsLoopbackHTTP && (host == "127.0.0.1" || host == "::1" || host == "localhost")
    }
}

public extension TidalStream {
    /// The codec's name for display.
    var codecName: String {
        switch codec {
        case "flac": "FLAC"
        case "ec-3": "E-AC-3"
        case "ac-4": "AC-4"
        case let other where other.hasPrefix("mp4a"): "AAC"
        case let other: other.uppercased()
        }
    }

    /// What the signal path says arrived.
    var delivered: StreamDelivery {
        var delivery = StreamDelivery(service: Tidal.name, quality: tier.quality, asked: asked.quality, codec: codecName,
                                      bitDepth: isFLAC ? bitDepth : nil, sampleRate: sampleRate, isAtmos: isAtmos, rewrapped: isRewrapped,
                                      fileExtension: fileExtension)
        delivery.atmosMix = isAtmos ? nil : atmosMix
        return delivery
    }
}
