//
// Vespertine: TIDAL (unofficial, beta). Dolby Atmos. TIDAL's old API sends this client the stereo version of an Atmos song
// whatever it is asked; its public API's track manifests (openapi.tidal.com/v2, as TIDAL's own iOS and Android players ask)
// send the Atmos mix, E-AC-3 JOC at about 768 kb/s, only as protected HLS under FairPlay (measured 8 Dec 2026). So the mix is
// played by macOS's own player, with the licence asked of TIDAL's licence server for the signed-in subscriber, exactly as
// TIDAL's own player does; the keys never leave macOS's media stack. Only songs TIDAL lists with a mix are asked for, only
// while the listener's Atmos switch is on, and only FairPlay is taken: anything else plays the stereo version, which says why.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineStreaming

enum TidalAtmos {
    /// Whether an address TIDAL named for the playlist, the certificate or the licence may be asked: https on TIDAL's own
    /// hosts (http on this Mac for the tests' fake TIDAL only).
    static func acceptable(_ url: URL, allowsLoopbackHTTP: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return host == "tidal.com" || host.hasSuffix(".tidal.com") }
        return scheme == "http" && allowsLoopbackHTTP && (host == "127.0.0.1" || host == "::1" || host == "localhost")
    }

    /// What the track manifests sent for a song's Atmos mix.
    enum Answer: Equatable {
        /// HLS of E-AC-3 JOC under FairPlay.
        case fairPlay(playlist: URL, certificate: URL, licence: URL)
        /// Anything else: another DRM, none, another format, or an address that isn't TIDAL's.
        case notTaken
    }

    /// Reads the public API's track manifest answer (JSON:API).
    static func read(_ data: Data, allowsLoopbackHTTP: Bool) throws -> Answer {
        let document = try TidalJSON.object(data)
        guard let attributes = (document["data"] as? [String: Any])?["attributes"] as? [String: Any] else { throw StreamingError.malformedAnswer }
        let formats = (attributes["formats"] as? [Any] ?? []).compactMap { TidalJSON.string($0)?.uppercased() }
        guard formats.contains("EAC3_JOC"), TidalJSON.string(attributes["trackPresentation"])?.uppercased() ?? "FULL" == "FULL",
              let drm = attributes["drmData"] as? [String: Any], TidalJSON.string(drm["drmSystem"])?.uppercased() == "FAIRPLAY",
              let playlist = TidalJSON.string(attributes["uri"]).flatMap(URL.init(string:)),
              let certificate = TidalJSON.string(drm["certificateUrl"]).flatMap(URL.init(string:)),
              let licence = TidalJSON.string(drm["licenseUrl"]).flatMap(URL.init(string:)),
              [playlist, certificate, licence].allSatisfy({ acceptable($0, allowsLoopbackHTTP: allowsLoopbackHTTP) }) else {
            return .notTaken
        }
        return .fairPlay(playlist: playlist, certificate: certificate, licence: licence)
    }

    /// Asks the track manifests for the song's Atmos mix: HLS, E-AC-3 JOC only, an https playlist, for playback.
    static func ask(_ trackID: String, client: TidalClient, allowsLoopbackHTTP: Bool) async throws -> Answer {
        guard TidalID.isNumeric(trackID) else { throw StreamingError.malformedAnswer }
        let data: Data
        do {
            data = try await client.openAPI("trackManifests/\(trackID)", [("adaptive", "false"), ("formats", "EAC3_JOC"), ("manifestType", "HLS"),
                                                                       ("uriScheme", "HTTPS"), ("usage", "PLAYBACK")], .playback)
        } catch let refusal as TidalRefusal {
            if refusal.isTokenProblem { throw StreamingError.signedOut }
            return .notTaken
        }
        return try read(data, allowsLoopbackHTTP: allowsLoopbackHTTP)
    }
}

/// A song's Dolby Atmos mix from TIDAL, for macOS's own player: the playlist, and the licence from TIDAL.
final class TidalProtectedStream: ProtectedStream, DeliveredStream, @unchecked Sendable {
    let trackID: String
    let playlist: URL
    let rendering = SystemRendering(format: DolbyAtmos.codecName, objectLayout: nil, spatial: false, protected: true)
    let delivery: StreamDelivery
    private let certificateURL: URL
    private let licenceURL: URL
    private let client: TidalClient
    /// The playback session TIDAL's licence server is told, one a song, as TIDAL's own player does.
    private let sessionID = UUID().uuidString.lowercased()
    private let failed: @Sendable (String, any Error) -> Void

    init(trackID: String, playlist: URL, certificate: URL, licence: URL, client: TidalClient, ceiling: StreamQuality,
         failed: @escaping @Sendable (String, any Error) -> Void) {
        self.trackID = trackID
        self.playlist = playlist
        certificateURL = certificate
        licenceURL = licence
        self.client = client
        self.failed = failed
        var delivery = StreamDelivery(service: Tidal.name, quality: ceiling, asked: ceiling, codec: "E-AC-3 JOC", sampleRate: 48_000, isAtmos: true,
                                      fileExtension: "m3u8")
        delivery.protected = true
        self.delivery = delivery
    }

    /// FairPlay's application certificate: TIDAL's, fetched without the token, as TIDAL's own player does.
    func certificate() async throws -> Data {
        let request = URLRequest(url: certificateURL, cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await client.http.send(request, .playback)
        guard response.statusCode == 200, !data.isEmpty else { throw StreamingError.status(response.statusCode) }
        return data
    }

    /// The content key, from TIDAL's licence server, for the signed-in subscriber.
    func contentKey(for request: Data) async throws -> Data {
        try await client.licence(licenceURL, body: request, sessionID: sessionID)
    }

    func couldNotPlay(_ error: any Error) { failed(trackID, error) }
}
