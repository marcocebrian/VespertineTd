//
// Vespertine: a fake TIDAL on 127.0.0.1 for the TIDAL tests. It answers the OAuth endpoints (device authorization, the token
// endpoint for codes, device codes and refreshes), the sign-in page's redirect, and the private API's endpoints the provider
// uses, the way open-source TIDAL clients describe them, with a fictional account and catalogue. It notes everything it was
// asked. Nothing in it is TIDAL's: the client ids are made up.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
@testable import VespertineTidal
@testable import VespertineUPnP

final class FakeTidal: @unchecked Sendable {
    static let deviceClient = TidalClientCredentials.Client(id: "fixture-device", secret: "fixture-device-secret")
    static let pkceClient = TidalClientCredentials.Client(id: "fixture-pkce", secret: "fixture-pkce-secret")
    static let credentials = TidalClientCredentials(deviceCode: deviceClient, pkce: pkceClient)

    struct Request: Equatable {
        var method: String
        var path: String
        var query: [String: String]
        var form: [String: String]
        var authorization: String?
        var range: String? = nil
        /// Every header, names in lower case.
        var headers: [String: String] = [:]
        var body = Data()
    }

    /// How the public API's track manifests answer a request for a song's Dolby Atmos mix (E-AC-3 JOC).
    enum AtmosManifest: Equatable, CustomStringConvertible {
        /// HLS with FairPlay, as TIDAL answers this client (measured 2026-12-08).
        case fairPlay
        /// The same manifest under Widevine.
        case widevine
        /// No DRM data at all.
        case unprotected
        case refuse(status: Int, code: String)
        /// The stereo hi-res version only (what a song without a mix gets).
        case stereoOnly

        var description: String {
            switch self {
            case .fairPlay: "FairPlay"
            case .widevine: "Widevine"
            case .unprotected: "unprotected"
            case .refuse(let status, let code): "refused \(status) \(code)"
            case .stereoOnly: "stereo only"
            }
        }
    }

    static let fairPlayCertificate = Data("fake FairPlay application certificate".utf8)
    /// The fake licence server's answer (CKC) to a request (SPC).
    static func contentKey(for spc: Data) -> Data { Data("CKC for ".utf8) + spc }

    enum Mood: Equatable { case fine, tooMany(retryAfter: Int?), broken }

    /// How a device code answers when it is polled: in order, then the last one forever.
    enum Poll: Equatable { case pending, slowDown, approved, expired, denied }

    struct Device {
        var userCode: String
        var polls: [Poll]
        var asked = 0
    }

    struct State {
        var mood = Mood.fine
        var tokenMood = Mood.fine
        var devices: [String: Device] = [:]
        var nextPolls: [Poll] = [.pending, .approved]
        /// Codes the sign-in page handed out: code → (challenge, unique key).
        var codes: [String: (challenge: String, uniqueKey: String)] = [:]
        /// Access tokens TIDAL takes.
        var accessTokens: Set<String> = []
        /// Refresh tokens TIDAL takes.
        var refreshTokens: Set<String> = []
        /// A refresh is held until this is false (tests of two refreshes meeting).
        var holdRefresh = false
        /// The answer to a refresh when it isn't a new token: a status and an OAuth error.
        var refreshRefusal: (status: Int, error: String)?
        var issued = 0
        /// The token answer names the user and their country (as the device flow's does); off, the sessions endpoint is asked.
        var tokenNamesUser = true
        var requests: [Request] = []
        var released = false

        // The API's catalogue (Fixtures/api/catalogue.json) and the account's collection.
        var tracks: [String: [String: Any]] = [:]
        var albums: [String: [String: Any]] = [:]
        var artists: [String: [String: Any]] = [:]
        var playlists: [String: [String: Any]] = [:]
        var playlistItems: [String: [String]] = [:]
        var favoriteTracks: [String] = []
        var favoriteAlbums: [String] = []
        var favoriteArtists: [String] = []
        var ownPlaylists: [String] = []
        var heartedPlaylists: [String] = []
        /// The most items a page holds, whatever was asked (TIDAL may send fewer than asked).
        var pageCap = 100
        /// Answers the first page whatever offset is asked (a server that ignores it).
        var ignoresOffset = false
        /// The country the account's requests must name.
        var country = "NL"
        /// What a playback request is answered with, by track and tier asked; anything not in here gets the track's own
        /// best tier at most, as TIDAL answers.
        var playback: [String: [TidalTier: Playback]] = [:]
        /// What a track's DASH answer holds, when not the default manifest.
        var manifests: [String: String] = [:]
        /// Tracks whose answer says Dolby Atmos.
        var atmos: Set<String> = []
        /// The signed media addresses' version: an address of an older one has expired (403), as TIDAL's do after a while.
        var mediaVersion = 1
        /// Which fixture set a track's DASH segments come from ("hires" unless named here).
        var mediaSet: [String: String] = [:]
        /// Media servers that ignore Range and send the whole file.
        var ignoresRanges = false
        /// The track manifests' answer for a song's Atmos mix, when not the default (FairPlay for a song with a mix, the
        /// stereo version for one without).
        var atmosManifests: [String: AtmosManifest] = [:]
        /// The FairPlay licence server's status.
        var licenceStatus = 200
        /// This fork: routes of the API a test answers itself (playlist writes); nil falls through to the fake's own.
        var extraAPI: (@Sendable (HTTPRequest) -> HTTPResponse?)?
    }

    /// One playback answer.
    enum Playback: Equatable {
        case bts(codec: String, mime: String, urls: [String], encryption: String)
        case dash(String)
        case refuse(status: Int, subStatus: Int?)
        case preview
        case unknownManifest
    }

    /// The default hi-res manifest for a track: the three segments of Fixtures/dash/hires at 96 kHz, addressed by $Number$.
    func defaultManifest(_ trackID: String, codecs: String = "flac", protected: Bool = false, version: Int = 1) -> String {
        let base = "http://127.0.0.1:\(port)/media/\(trackID)"
        return """
        <?xml version='1.0' encoding='UTF-8'?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" xmlns:cenc="urn:mpeg:cenc:2013" profiles="urn:mpeg:dash:profile:isoff-main:2011" type="static" minBufferTime="PT3.993S" mediaPresentationDuration="PT1.500S">
         <Period id="0">
          <AdaptationSet id="0" contentType="audio" mimeType="audio/mp4" segmentAlignment="true">
           \(protected ? #"<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011" value="cenc" cenc:default_KID="00000000-0000-0000-0000-000000000000"/>"# : "")
           <Representation id="FLAC,96000,24" codecs="\(codecs)" bandwidth="2880000" audioSamplingRate="96000">
            <SegmentTemplate timescale="96000" initialization="\(base)/0.mp4?token=t&amp;v=\(version)" media="\(base)/$Number$.mp4?token=t&amp;v=\(version)" startNumber="1">
             <SegmentTimeline><S d="40960" r="1"/><S d="38080"/></SegmentTimeline>
            </SegmentTemplate>
           </Representation>
          </AdaptationSet>
         </Period>
        </MPD>
        """
    }

    private func playback(_ trackID: String, _ asked: TidalTier, _ state: State) -> HTTPResponse {
        guard let track = state.tracks[trackID] else {
            return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Asset is not available in your region"], status: 404)
        }
        let decoded = try! JSONDecoder().decode(TidalTrack.self, from: JSONSerialization.data(withJSONObject: track))
        let tier = min(asked, decoded.bestTier)
        let answer = state.playback[trackID]?[asked] ?? {
            switch tier {
            case .hiResLossless: return .dash(state.manifests[trackID] ?? defaultManifest(trackID, version: state.mediaVersion))
            case .lossless: return .bts(codec: "flac", mime: "audio/flac", urls: ["http://127.0.0.1:\(port)/media/\(trackID).flac" + (state.mediaVersion == 1 ? "" : "?v=\(state.mediaVersion)")], encryption: "NONE")
            case .high, .low: return .bts(codec: "mp4a.40.2", mime: "audio/mp4", urls: ["http://127.0.0.1:\(port)/media/\(trackID).m4a"], encryption: "NONE")
            }
        }()
        var body: [String: Any] = ["trackId": Int(trackID)!, "assetPresentation": "FULL", "audioMode": state.atmos.contains(trackID) ? "DOLBY_ATMOS" : "STEREO",
                                   "audioQuality": tier.rawValue, "manifestHash": "fake", "albumReplayGain": -7.5, "albumPeakAmplitude": 0.99,
                                   "trackReplayGain": -7.25, "trackPeakAmplitude": 0.977]
        if tier == .hiResLossless { body["bitDepth"] = 24; body["sampleRate"] = 96_000 }
        if tier == .lossless { body["bitDepth"] = 16; body["sampleRate"] = 44_100 }
        switch answer {
        case .bts(let codec, let mime, let urls, let encryption):
            var manifest: [String: Any] = ["mimeType": mime, "codecs": codec, "encryptionType": encryption, "urls": urls]
            if encryption != "NONE" { manifest["keyId"] = "ZmFrZS1rZXk=" }
            body["manifestMimeType"] = "application/vnd.tidal.bts"
            body["manifest"] = try! JSONSerialization.data(withJSONObject: manifest).base64EncodedString()
        case .dash(let mpd):
            body["manifestMimeType"] = "application/dash+xml"
            body["manifest"] = Data(mpd.utf8).base64EncodedString()
        case .refuse(let status, let subStatus):
            var refusal: [String: Any] = ["status": status, "userMessage": "Asset is not ready for playback"]
            if let subStatus { refusal["subStatus"] = subStatus }
            return Self.json(refusal, status: status)
        case .preview:
            body["assetPresentation"] = "PREVIEW"
            body["manifestMimeType"] = "application/vnd.tidal.bts"
            body["manifest"] = try! JSONSerialization.data(withJSONObject: ["mimeType": "audio/mp4", "codecs": "mp4a.40.2", "encryptionType": "NONE",
                                                                         "urls": ["http://127.0.0.1:\(port)/media/preview.m4a"]]).base64EncodedString()
        case .unknownManifest:
            body["manifestMimeType"] = "application/vnd.tidal.emu"
            body["manifest"] = Data("{}".utf8).base64EncodedString()
        }
        return Self.json(body)
    }

    static let userID = "31415926"

    /// The public API's track manifest (JSON:API), as TIDAL answers it: HLS for the song's Atmos mix under FairPlay.
    private func trackManifest(_ request: HTTPRequest, _ trackID: String, _ state: State) -> HTTPResponse {
        guard let token = bearer(request), state.accessTokens.contains(token) else {
            return Self.json(["errors": [["code": "UNAUTHORIZED", "status": "401"]]], status: 401)
        }
        guard request.method == "GET", request.query["usage"] == "PLAYBACK", request.query["manifestType"] != nil,
              request.query["formats"] != nil, request.query["uriScheme"] != nil, request.query["adaptive"] != nil else { return .status(400) }
        guard let track = state.tracks[trackID] else {
            return Self.json(["errors": [["code": "CONTENT_NOT_FOUND", "status": "404"]]], status: 404)
        }
        let modes = (track["audioModes"] as? [String] ?? []) + ((track["mediaMetadata"] as? [String: Any])?["tags"] as? [String] ?? [])
        let answer = state.atmosManifests[trackID] ?? (modes.contains("DOLBY_ATMOS") ? .fairPlay : .stereoOnly)
        let base = "http://127.0.0.1:\(port)"
        var attributes: [String: Any] = ["trackPresentation": "FULL", "hash": "fake", "uri": "\(base)/hls/\(trackID)/master.m3u8?token=t",
                                         "formats": ["EAC3_JOC"]]
        let fairPlay: [String: Any] = ["drmSystem": "FAIRPLAY", "licenseUrl": "\(base)/fp/license", "certificateUrl": "\(base)/fp/certificate",
                                       "initData": ["skd://0123456789ABCDEF0123456789ABCDEF"]]
        switch answer {
        case .fairPlay: attributes["drmData"] = fairPlay
        case .widevine: attributes["drmData"] = ["drmSystem": "WIDEVINE", "licenseUrl": "\(base)/wv/license"]
        case .unprotected: break
        case .refuse(let status, let code): return Self.json(["errors": [["code": code, "status": "\(status)"]]], status: status)
        case .stereoOnly:
            attributes["formats"] = ["FLAC_HIRES"]
            attributes["drmData"] = ["drmSystem": "WIDEVINE", "licenseUrl": "\(base)/wv/license"]
        }
        return Self.json(["data": ["id": trackID, "type": "trackManifests", "attributes": attributes], "links": ["self": "/trackManifests/\(trackID)"]])
    }

    static func fixture(_ name: String) -> URL {
        Bundle.module.resourceURL!.appending(path: "Fixtures").appending(path: name)
    }

    /// Loads the fictional catalogue, and gives the account a collection from it.
    func loadCatalogue() throws {
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixture("api/catalogue.json"))) as! [String: Any]
        func byID(_ key: String, _ id: String = "id") -> [String: [String: Any]] {
            var table: [String: [String: Any]] = [:]
            for entry in catalogue[key] as! [[String: Any]] { table["\(entry[id]!)"] = entry }
            return table
        }
        let items = (catalogue["playlistItems"] as! [String: [Any]]).mapValues { $0.map { "\($0)" } }
        change { state in
            state.tracks = byID("tracks")
            state.albums = byID("albums")
            state.artists = byID("artists")
            state.playlists = byID("playlists", "uuid")
            state.playlistItems = items
            state.favoriteTracks = ["99900001", "99900002", "99900004", "99900006"]
            state.favoriteAlbums = ["88800001", "88800002"]
            state.favoriteArtists = ["7700001"]
            state.ownPlaylists = ["5e6f7a8b-0000-4000-8000-00000000c001"]
            state.heartedPlaylists = ["5e6f7a8b-0000-4000-8000-00000000c002", "5e6f7a8b-0000-4000-8000-00000000c001"]
        }
    }

    /// A page of `items` as TIDAL answers one, for the offset and limit asked.
    private static func page(_ items: [Any], _ query: [String: String], _ state: State) -> HTTPResponse {
        let limit = min(Int(query["limit"] ?? "10") ?? 10, state.pageCap)
        let offset = state.ignoresOffset ? 0 : Int(query["offset"] ?? "0") ?? 0
        let slice = Array(items.dropFirst(offset).prefix(limit))
        return json(["limit": limit, "offset": offset, "totalNumberOfItems": items.count, "items": slice])
    }

    private func api(_ request: HTTPRequest, _ state: State) -> HTTPResponse {
        guard let token = bearer(request), state.accessTokens.contains(token) else {
            return Self.json(["status": 401, "subStatus": 11002, "userMessage": "Token has expired"], status: 401)
        }
        guard request.query["countryCode"] == state.country else {
            return Self.json(["status": 400, "subStatus": 1002, "userMessage": "Missing countryCode"], status: 400)
        }
        if let answer = state.extraAPI?(request) { return answer }
        let parts = request.path.split(separator: "/").map(String.init).dropFirst()  // after "v1"
        let user = "users/\(Self.userID)"
        let path = parts.joined(separator: "/")
        func favorites(_ ids: [String], _ table: [String: [String: Any]]) -> [Any] {
            ids.compactMap { table[$0] }.map { ["created": "2026-11-01T10:00:00.000+0000", "item": $0] }
        }
        switch (request.method, path) {
        case ("GET", "\(user)/favorites/tracks"):
            return Self.page(favorites(state.favoriteTracks, state.tracks), request.query, state)
        case ("GET", "\(user)/favorites/albums"):
            return Self.page(favorites(state.favoriteAlbums, state.albums), request.query, state)
        case ("GET", "\(user)/favorites/artists"):
            return Self.page(favorites(state.favoriteArtists, state.artists), request.query, state)
        case ("GET", "\(user)/playlists"):
            return Self.page(state.ownPlaylists.compactMap { state.playlists[$0] }, request.query, state)
        case ("GET", "\(user)/favorites/playlists"):
            return Self.page(favorites(state.heartedPlaylists, state.playlists), request.query, state)
        case ("POST", "\(user)/favorites/tracks"):
            let form = Self.form(request.body)
            guard let id = form["trackIds"], state.tracks[id] != nil else { return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Track not found"], status: 404) }
            change { if !$0.favoriteTracks.contains(id) { $0.favoriteTracks.insert(id, at: 0) } }
            return HTTPResponse(status: 200, headers: [("Content-Length", "0")])
        case ("DELETE", let p) where p.hasPrefix("\(user)/favorites/tracks/"):
            let id = String(p.dropFirst("\(user)/favorites/tracks/".count))
            change { $0.favoriteTracks.removeAll { $0 == id } }
            return HTTPResponse(status: 200, headers: [("Content-Length", "0")])
        case ("GET", "search"):
            let text = (request.query["query"] ?? "").lowercased()
            let tracks = state.tracks.values.filter { ($0["title"] as? String ?? "").lowercased().contains(text) }.sorted { "\($0["id"]!)" < "\($1["id"]!)" }
            let albums = state.albums.values.filter { ($0["title"] as? String ?? "").lowercased().contains(text) }
            let artists = state.artists.values.filter { ($0["name"] as? String ?? "").lowercased().contains(text) }
            let playlists = state.playlists.values.filter { ($0["title"] as? String ?? "").lowercased().contains(text) }
            func page(_ items: [Any]) -> [String: Any] { ["limit": 10, "offset": 0, "totalNumberOfItems": items.count, "items": items] }
            return Self.json(["tracks": page(tracks), "albums": page(albums), "artists": page(artists), "playlists": page(playlists),
                              "videos": page([]), "topHit": ["type": "TRACKS", "value": tracks.first ?? [:]]])
        default:
            break
        }
        guard request.method == "GET" else { return .status(405) }
        switch parts.count {
        case 2 where parts.first == "albums":
            guard let album = state.albums[parts.last!] else { break }
            return Self.json(album)
        case 3 where parts.first == "albums" && parts.last == "tracks":
            let id = parts[parts.startIndex + 1]
            let tracks = state.tracks.values.filter { "\(($0["album"] as? [String: Any])?["id"] ?? "")" == id }
                .sorted { (($0["volumeNumber"] as? Int ?? 1), ($0["trackNumber"] as? Int ?? 0)) < (($1["volumeNumber"] as? Int ?? 1), ($1["trackNumber"] as? Int ?? 0)) }
            return Self.page(tracks, request.query, state)
        case 2 where parts.first == "tracks":
            guard let track = state.tracks[parts.last!] else { break }
            return Self.json(track)
        case 2 where parts.first == "artists":
            guard let artist = state.artists[parts.last!] else { break }
            return Self.json(artist)
        case 3 where parts.first == "artists" && parts.last == "albums":
            let id = parts[parts.startIndex + 1]
            let albums = state.albums.values.filter { "\(($0["artist"] as? [String: Any])?["id"] ?? "")" == id }.sorted { "\($0["id"]!)" < "\($1["id"]!)" }
            return Self.page(albums, request.query, state)
        case 3 where parts.first == "artists" && parts.last == "toptracks":
            let id = parts[parts.startIndex + 1]
            let tracks = state.tracks.values.filter { "\(($0["artist"] as? [String: Any])?["id"] ?? "")" == id }.sorted { "\($0["id"]!)" < "\($1["id"]!)" }
            return Self.page(tracks, request.query, state)
        case 3 where parts.first == "tracks" && parts.last == "playbackinfopostpaywall":
            guard request.query["playbackmode"] == "STREAM", request.query["assetpresentation"] == "FULL",
                  let asked = TidalTier(rawValue: request.query["audioquality"] ?? "") else { return .status(400) }
            return playback(parts[parts.startIndex + 1], asked, state)
        case 3 where parts.first == "playlists" && parts.last == "items":
            let uuid = parts[parts.startIndex + 1]
            guard let items = state.playlistItems[uuid] else { break }
            let entries: [Any] = items.map { id in
                id == "video" ? ["type": "video", "item": ["id": 1, "title": "A video"]] as [String: Any]
                    : ["type": "track", "item": state.tracks[id] ?? [:], "cut": NSNull()] as [String: Any]
            }
            return Self.page(entries, request.query, state)
        default:
            break
        }
        return Self.json(["status": 404, "subStatus": 2001, "userMessage": "The requested resource could not be found"], status: 404)
    }

    private let lock = NSLock()
    private var state = State()
    private var server: HTTPServer!
    private(set) var port: UInt16 = 0

    init() async throws {
        server = HTTPServer(maximumConnections: 64, admits: { $0 == "127.0.0.1" || $0 == "::1" }) { [weak self] request in
            await self?.handle(request) ?? .status(503)
        }
        port = try await server.start()
    }

    func stop() {
        lock.withLock { state.released = true }
        server.stop()
    }

    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var endpoints: TidalEndpoints { .local(base) }

    func change(_ body: (inout State) -> Void) { lock.withLock { body(&state) } }
    func read<T>(_ body: (State) -> T) -> T { lock.withLock { body(state) } }
    var requests: [Request] { read(\.requests) }
    func requests(_ path: String) -> [Request] { requests.filter { $0.path == path } }

    /// Makes a token pair TIDAL takes, as a sign-in would have.
    func issue() -> (access: String, refresh: String) {
        lock.withLock {
            state.issued += 1
            let pair = ("access-\(state.issued)", "refresh-\(state.issued)")
            state.accessTokens.insert(pair.0)
            state.refreshTokens.insert(pair.1)
            return pair
        }
    }

    /// What TIDAL's page does once the listener has signed in: sends the browser to the redirect with a code for this
    /// challenge. `echoState`: whether the redirect carries the sign-in's state back.
    func approve(_ page: URL, echoState: Bool = true, state stateOverride: String? = nil) -> URL {
        var items: [String: String] = [:]
        for item in URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? [] { items[item.name] = item.value ?? "" }
        let code = "code-\(UUID().uuidString.prefix(8))"
        lock.withLock { state.codes[code] = (items["code_challenge"] ?? "", items["client_unique_key"] ?? "") }
        var answer = URLComponents(string: items["redirect_uri"] ?? "")!
        answer.queryItems = [URLQueryItem(name: "code", value: code), URLQueryItem(name: "client_unique_key", value: items["client_unique_key"])]
        if echoState { answer.queryItems?.append(URLQueryItem(name: "state", value: stateOverride ?? items["state"])) }
        return answer.url!
    }

    // MARK: Answers

    static func json(_ object: Any, status: Int = 200, headers: [(String, String)] = []) -> HTTPResponse {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json"), ("Content-Length", "\(data.count)")] + headers, body: .data(data))
    }

    static func oauthError(_ error: String, status: Int = 400) -> HTTPResponse {
        json(["status": status, "error": error, "sub_status": 1002, "error_description": "Fake TIDAL says \(error)"], status: status)
    }

    static func form(_ body: Data) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            fields[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        return fields
    }

    private func tokens(access: String, refresh: String?, user: Bool) -> HTTPResponse {
        var answer: [String: Any] = ["access_token": access, "token_type": "Bearer", "expires_in": 604_800, "scope": "r_usr w_usr w_sub"]
        if let refresh { answer["refresh_token"] = refresh }
        if user {
            answer["user_id"] = 31_415_926
            answer["user"] = ["userId": 31_415_926, "countryCode": "NL", "username": "vesper.listener", "email": "listener@example.invalid"]
        }
        return Self.json(answer)
    }

    private func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let form = request.method == "POST" ? Self.form(request.body) : [:]
        let noted = Request(method: request.method, path: request.path, query: request.query, form: form, authorization: request.headers["authorization"],
                            range: request.headers["range"], headers: request.headers, body: request.body)
        let state = lock.withLock { () -> State in
            self.state.requests.append(noted)
            return self.state
        }
        let isToken = request.path.hasPrefix("/v1/oauth2/")
        switch isToken ? state.tokenMood : state.mood {
        case .fine: break
        case .tooMany(let retry): return HTTPResponse(status: 429, headers: [("Content-Length", "0")] + (retry.map { [("Retry-After", "\($0)")] } ?? []))
        case .broken: return .status(500)
        }
        switch request.path {
        case "/v1/oauth2/device_authorization":
            guard form["client_id"] == Self.deviceClient.id else { return Self.oauthError("invalid_client", status: 401) }
            let code = "device-\(UUID().uuidString.prefix(8))"
            lock.withLock { self.state.devices[code] = Device(userCode: "VSPR-QRTT", polls: self.state.nextPolls) }
            return Self.json(["deviceCode": code, "userCode": "VSPR-QRTT", "verificationUri": "link.tidal.com",
                              "verificationUriComplete": "link.tidal.com/VSPR-QRTT", "expiresIn": 300, "interval": 2])
        case "/v1/oauth2/token":
            return await token(form, state)
        case "/v1/sessions":
            guard let token = bearer(request), state.accessTokens.contains(token) else { return Self.json(["status": 401, "subStatus": 11002, "userMessage": "Token expired"], status: 401) }
            return Self.json(["sessionId": "session-1", "userId": 31_415_926, "countryCode": "NL", "channelId": 1, "partnerId": 1])
        case let path where path.hasPrefix("/media/"):
            // A signed address of an older version has expired.
            if Int(request.query["v"] ?? "1") ?? 1 < state.mediaVersion { return .status(403) }
            // A hi-res song's segments are its fixture set's: /media/<id>/0.mp4 is its init segment. /media/<id>.flac is the
            // CD set's whole file (a Lossless song's one file).
            let name = (path as NSString).lastPathComponent
            let file: String
            if name.hasSuffix(".m4a") {
                file = "aac/source.m4a"
            } else if name.hasSuffix(".flac") {
                file = "dash/\(state.mediaSet[(name as NSString).deletingPathExtension] ?? "cd")/source.flac"
            } else {
                let track = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                guard let number = Int((name as NSString).deletingPathExtension) else { return .status(404) }
                let set = state.mediaSet[track] ?? "hires"
                // "enca": the hi-res set with its sample entry marked encrypted.
                if set == "enca", number == 0, var data = try? Data(contentsOf: Self.fixture("dash/hires/init.mp4")),
                   let range = data.range(of: Data("fLaC".utf8)) {
                    data.replaceSubrange(range, with: Data("enca".utf8))
                    return HTTPResponse(status: 200, headers: [("Content-Type", "video/mp4"), ("Content-Length", "\(data.count)")], body: .data(data))
                }
                file = number == 0 ? "dash/\(set == "enca" ? "hires" : set)/init.mp4" : "dash/\(set == "enca" ? "hires" : set)/segment-\(number).m4s"
            }
            guard let data = try? Data(contentsOf: Self.fixture(file)) else { return .status(404) }
            let type = name.hasSuffix(".flac") ? "audio/flac" : (name.hasSuffix(".m4a") ? "audio/mp4" : "video/mp4")
            if !state.ignoresRanges, let range = request.headers["range"], let part = Self.range(range, count: data.count) {
                return HTTPResponse(status: 206, headers: [("Content-Type", type), ("Content-Length", "\(part.count)"), ("Accept-Ranges", "bytes"),
                                                           ("Content-Range", "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)")],
                                    body: .data(data.subdata(in: part)))
            }
            return HTTPResponse(status: 200, headers: [("Content-Type", type), ("Content-Length", "\(data.count)")], body: .data(data))
        case let path where path.hasPrefix("/v2/trackManifests/"):
            return trackManifest(request, String(path.dropFirst("/v2/trackManifests/".count)), state)
        case "/fp/certificate":
            guard request.method == "GET", request.headers["authorization"] == nil else { return .status(400) }
            return HTTPResponse(status: 200, headers: [("Content-Type", "application/octet-stream"), ("Content-Length", "\(Self.fairPlayCertificate.count)")], body: .data(Self.fairPlayCertificate))
        case "/fp/license":
            guard request.method == "POST", let token = bearer(request), state.accessTokens.contains(token),
                  request.headers["content-type"] == "application/octet-stream", request.headers["x-tidal-streaming-session-id"] != nil else {
                return .status(401)
            }
            guard state.licenceStatus == 200 else { return Self.json(["status": state.licenceStatus], status: state.licenceStatus) }
            let ckc = Self.contentKey(for: request.body)
            return HTTPResponse(status: 200, headers: [("Content-Type", "application/octet-stream"), ("Content-Length", "\(ckc.count)")], body: .data(ckc))
        case let path where path.hasPrefix("/images/"):
            guard path.hasSuffix(".jpg"), request.headers["authorization"] == nil else { return .status(404) }
            let picture = Data("JFIF picture of \(path)".utf8)
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Content-Length", "\(picture.count)")], body: .data(picture))
        case let path where path.hasPrefix("/v1/"):
            return api(request, state)
        default:
            return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Not found"], status: 404)
        }
    }

    /// The bytes a `Range: bytes=a-b` header asks for, within `count`.
    static func range(_ header: String, count: Int) -> Range<Int>? {
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let start = Int(parts[0]), start < count else { return nil }
        let end = parts[1].isEmpty ? count - 1 : min(count - 1, Int(parts[1]) ?? count - 1)
        guard end >= start else { return nil }
        return start..<end + 1
    }

    func bearer(_ request: HTTPRequest) -> String? {
        guard let value = request.headers["authorization"], value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }

    private func token(_ form: [String: String], _ state: State) async -> HTTPResponse {
        switch form["grant_type"] {
        case "urn:ietf:params:oauth:grant-type:device_code":
            guard form["client_id"] == Self.deviceClient.id, form["client_secret"] == Self.deviceClient.secret else { return Self.oauthError("invalid_client", status: 401) }
            guard let code = form["device_code"], let device = state.devices[code] else { return Self.oauthError("invalid_grant") }
            let poll = device.polls[min(device.asked, device.polls.count - 1)]
            lock.withLock { self.state.devices[code]?.asked += 1 }
            switch poll {
            case .pending: return Self.oauthError("authorization_pending")
            case .slowDown: return Self.oauthError("slow_down")
            case .expired: return Self.oauthError("expired_token")
            case .denied: return Self.oauthError("access_denied")
            case .approved:
                let pair = issue()
                return tokens(access: pair.access, refresh: pair.refresh, user: state.tokenNamesUser)
            }
        case "authorization_code":
            guard form["client_id"] == Self.pkceClient.id, let code = form["code"], let issued = state.codes[code] else { return Self.oauthError("invalid_grant") }
            let verifier = form["code_verifier"] ?? ""
            let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            guard expected == issued.challenge, form["client_unique_key"] == issued.uniqueKey else { return Self.oauthError("invalid_grant") }
            lock.withLock { _ = self.state.codes.removeValue(forKey: code) }
            let pair = issue()
            return tokens(access: pair.access, refresh: pair.refresh, user: state.tokenNamesUser)
        case "refresh_token":
            while lock.withLock({ self.state.holdRefresh && !self.state.released }) { try? await Task.sleep(for: .milliseconds(5)) }
            if let refusal = read(\.refreshRefusal) { return Self.oauthError(refusal.error, status: refusal.status) }
            guard let refresh = form["refresh_token"], read({ $0.refreshTokens.contains(refresh) }) else { return Self.oauthError("invalid_grant") }
            let known = [Self.deviceClient, Self.pkceClient].first { $0.id == form["client_id"] }
            guard let known, form["client_secret"] == known.secret else { return Self.oauthError("invalid_client", status: 401) }
            let access = lock.withLock { () -> String in
                self.state.issued += 1
                let access = "access-\(self.state.issued)"
                self.state.accessTokens.insert(access)
                return access
            }
            // TIDAL answers a refresh with a new access token and no new refresh token.
            return tokens(access: access, refresh: nil, user: false)
        default:
            return Self.oauthError("unsupported_grant_type")
        }
    }
}
