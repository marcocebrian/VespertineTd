//
// Vespertine: a fake TIDAL on 127.0.0.1 for QA (`-VespertineTidalDemo <media dir>`, on a test library only). It answers the
// private API's catalogue, collection and playback endpoints the provider uses, with a fictional catalogue (The Vesper
// Quartet, Lumen Fields, Nora Halvorsen) and the synthetic media `scripts/make-tidal-demo-media.sh` makes: Lossless as one
// FLAC file, Max as DASH FLAC at 24/96 and 24/192, High as AAC, a 5.1 E-AC-3 stream standing in for Dolby Atmos, and one
// song that only comes protected. Nothing in it is TIDAL's, and nothing is sent to TIDAL.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineTidal
import VespertineUPnP

nonisolated final class TidalDemoServer: @unchecked Sendable {
    static let client = TidalClientCredentials.Client(id: "qa-demo")
    static let credentials = TidalClientCredentials(deviceCode: client, pkce: client)
    static let userID = "31415926"
    static let token = "qa-demo-access"

    /// The sign-in the demo account starts with (kept in memory only).
    static var credential: TidalCredential {
        TidalCredential(method: .page, clientID: client.id, userID: userID, countryCode: "NL", userName: "vesper.listener",
                        accessToken: token, refreshToken: "qa-demo-refresh", expiresAt: Date().addingTimeInterval(86_400))
    }

    private let media: URL
    private var server: HTTPServer!
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var hearted: [String] = ["88800001", "88800003", "88800004"]
    /// The playlists as this fork's sync edits them, each with its etag (this fork).
    private var lists: [(uuid: String, title: String, own: Bool, tracks: [String], etag: Int)] = TidalDemoServer.playlists.map { ($0.uuid, $0.title, $0.own, $0.tracks, 1) }

    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(media: URL) async throws {
        self.media = media
        server = HTTPServer(maximumConnections: 64, admits: { $0 == "127.0.0.1" || $0 == "::1" }) { [weak self] request in
            self?.handle(request) ?? .status(503)
        }
        port = try await server.start()
    }

    func stop() { server.stop() }

    // MARK: The catalogue (fictional)

    private struct Artist { let id, name, picture: String }
    private struct Album {
        let id, title, artist, year, cover, set: String
        var type = "ALBUM"
        let songs: [String]
    }

    private static func uuid(_ n: Int) -> String { String(format: "c0de%04d-0000-4000-8000-%012d", n, n) }

    private static let artists = [
        Artist(id: "7700001", name: "The Vesper Quartet", picture: uuid(7)),
        Artist(id: "7700002", name: "Lumen Fields", picture: uuid(8)),
        Artist(id: "7700003", name: "Nora Halvorsen", picture: uuid(6)),
    ]

    /// `set`: which media a song of the album plays from: hires192, hires96, cd, aac, atmos or protected.
    private static let albums = [
        Album(id: "88800001", title: "Obsidian Hours", artist: "7700001", year: "2025-03-14", cover: uuid(1), set: "hires192",
              songs: ["Lantern Theme", "Brass at Rest", "The Long Evening", "Coda for Two Clocks"]),
        Album(id: "88800002", title: "Quiet Brass", artist: "7700001", year: "2023-10-06", cover: uuid(2), set: "hires96",
              songs: ["First Light, Low", "Tarnish", "Slow Gold", "Nocturne in Copper"]),
        Album(id: "88800003", title: "Northern Lowlight", artist: "7700002", year: "2024-01-19", cover: uuid(3), set: "cd",
              songs: ["Fjord Lines", "Aurora, Unhurried", "Snowfield Hum"]),
        Album(id: "88800004", title: "Small Hours", artist: "7700002", year: "2026-11-07", cover: uuid(4), set: "atmos",
              songs: ["Around the Room", "Overhead"]),
        Album(id: "88800005", title: "Signal and Noise", artist: "7700003", year: "2022-05-27", cover: uuid(5), set: "aac",
              songs: ["Carrier", "Static Garden", "Handshake"]),
        Album(id: "88800006", title: "Locked Room", artist: "7700003", year: "2026-02-13", cover: uuid(6), set: "protected", type: "EP",
              songs: ["The Key Is Elsewhere"]),
    ]

    private static func trackID(_ album: Album, _ index: Int) -> String { "999\(album.id.suffix(2))0\(index + 1)" }

    private static func set(of trackID: String) -> String? {
        albums.first { album in album.songs.indices.contains { Self.trackID(album, $0) == trackID } }?.set
    }

    private static func quality(_ set: String) -> (api: String, tags: [String], modes: [String]) {
        switch set {
        case "hires192", "hires96": ("HI_RES_LOSSLESS", ["LOSSLESS", "HIRES_LOSSLESS"], ["STEREO"])
        case "cd", "protected": ("LOSSLESS", ["LOSSLESS"], ["STEREO"])
        case "atmos": ("LOSSLESS", ["LOSSLESS", "DOLBY_ATMOS"], ["DOLBY_ATMOS", "STEREO"])
        default: ("HIGH", [], ["STEREO"])
        }
    }

    private static func artistJSON(_ id: String) -> [String: Any] {
        let artist = artists.first { $0.id == id }!
        return ["id": Int(artist.id)!, "name": artist.name, "type": "MAIN", "picture": artist.picture]
    }

    private static func albumJSON(_ album: Album) -> [String: Any] {
        let q = quality(album.set)
        return ["id": Int(album.id)!, "title": album.title, "cover": album.cover, "duration": 40 * album.songs.count,
                "numberOfTracks": album.songs.count, "numberOfVolumes": 1, "releaseDate": album.year, "type": album.type,
                "explicit": false, "audioQuality": q.api, "audioModes": q.modes, "mediaMetadata": ["tags": q.tags],
                "artist": artistJSON(album.artist), "artists": [artistJSON(album.artist)], "streamReady": true,
                "upc": "00000000\(album.id)", "copyright": "℗ 2026 A fictional label"]
    }

    private static func trackJSON(_ album: Album, _ index: Int) -> [String: Any] {
        let q = quality(album.set)
        return ["id": Int(trackID(album, index))!, "title": album.songs[index], "duration": 40, "trackNumber": index + 1, "volumeNumber": 1,
                "isrc": "QZVSP26\(album.id.suffix(3))\(index + 1)0", "explicit": false, "audioQuality": q.api, "audioModes": q.modes,
                "mediaMetadata": ["tags": q.tags], "artist": artistJSON(album.artist), "artists": [artistJSON(album.artist)],
                "album": ["id": Int(album.id)!, "title": album.title, "cover": album.cover], "streamReady": true, "allowStreaming": true,
                "replayGain": -8.5, "peak": 0.42]
    }

    private static var allTracks: [[String: Any]] {
        albums.flatMap { album in album.songs.indices.map { trackJSON(album, $0) } }
    }

    private static let playlists: [(uuid: String, title: String, own: Bool, tracks: [String])] = [
        ("5e6f7a8b-0000-4000-8000-00000000d001", "Late Listening", true, ["9990101", "9990301", "9990201", "9990102"]),
        ("5e6f7a8b-0000-4000-8000-00000000d002", "Rooms and Speakers", false, ["9990401", "9990402", "9990202"]),
    ]

    // MARK: Answering

    private func handle(_ request: VespertineUPnP.HTTPRequest) -> VespertineUPnP.HTTPResponse {
        let path = request.path
        if path.hasPrefix("/media/") { return mediaFile(request) }
        if path.hasPrefix("/images/") { return image(path) }
        guard path.hasPrefix("/v1/") else { return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Not found"], status: 404) }
        guard request.headers["authorization"] == "Bearer \(Self.token)" else {
            return Self.json(["status": 401, "subStatus": 11002, "userMessage": "Token has expired"], status: 401)
        }
        return api(request)
    }

    private func api(_ request: VespertineUPnP.HTTPRequest) -> VespertineUPnP.HTTPResponse {
        let parts = request.path.split(separator: "/").map(String.init).dropFirst()
        let route = parts.joined(separator: "/")
        let user = "users/\(Self.userID)"
        let hearted = lock.withLock { self.hearted }
        if let answer = forkAPI(request, route: route, user: user) { return answer }
        func favorites(_ items: [[String: Any]]) -> [Any] { items.map { ["created": "2026-11-01T10:00:00.000+0000", "item": $0] } }
        switch (request.method, route) {
        case ("GET", "\(user)/favorites/tracks"):
            let ids: Set<String> = ["9990501", "9990202", "9990601"]
            return Self.page(favorites(Self.allTracks.filter { ids.contains("\($0["id"]!)") }), request.query)
        case ("GET", "\(user)/favorites/albums"):
            return Self.page(favorites(hearted.compactMap { id in Self.albums.first { $0.id == id }.map(Self.albumJSON) }), request.query)
        case ("GET", "\(user)/favorites/artists"):
            return Self.page(favorites(Self.artists.prefix(2).map { Self.artistJSON($0.id) }), request.query)
        case ("GET", "\(user)/playlists"), ("GET", "\(user)/favorites/playlists"):
            let own = route.hasSuffix("/playlists") && !route.contains("favorites")
            let lists = lock.withLock { self.lists }.filter { $0.own == own }.map { list -> [String: Any] in
                ["uuid": list.uuid, "title": list.title, "numberOfTracks": list.tracks.count, "type": own ? "USER" : "EDITORIAL",
                 "creator": ["id": own ? Int(Self.userID)! : 0]]
            }
            return Self.page(own ? lists : favorites(lists), request.query)
        case ("POST", "\(user)/favorites/albums"):
            if let id = Self.form(request.body)["albumIds"], Self.albums.contains(where: { $0.id == id }) {
                lock.withLock { if !self.hearted.contains(id) { self.hearted.append(id) } }
            }
            return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Length", "0")])
        case ("DELETE", let p) where p.hasPrefix("\(user)/favorites/albums/"):
            let id = String(p.dropFirst("\(user)/favorites/albums/".count))
            lock.withLock { self.hearted.removeAll { $0 == id } }
            return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Length", "0")])
        case ("POST", "\(user)/favorites/tracks"), ("DELETE", _) where route.hasPrefix("\(user)/favorites/tracks/"):
            return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Length", "0")])
        case ("GET", "search"):
            let words = (request.query["query"] ?? "").lowercased().split(separator: " ").map(String.init)
            func hit(_ text: String) -> Bool { words.allSatisfy { text.lowercased().contains($0) } }
            let artists = Self.artists.filter { hit($0.name) }
            let albums = Self.albums.filter { album in hit(album.title + " " + Self.artists.first { $0.id == album.artist }!.name) }
            let tracks = Self.allTracks.filter { track in
                hit("\(track["title"]!) \(((track["artist"] as? [String: Any])?["name"] as? String) ?? "") \(((track["album"] as? [String: Any])?["title"] as? String) ?? "")")
            }
            func page(_ items: [Any]) -> [String: Any] { ["limit": 24, "offset": 0, "totalNumberOfItems": items.count, "items": items] }
            return Self.json(["artists": page(artists.map { Self.artistJSON($0.id) }), "albums": page(albums.map(Self.albumJSON)),
                              "tracks": page(tracks), "playlists": page([]), "videos": page([])])
        default:
            break
        }
        guard request.method == "GET" else { return .status(405) }
        let first = parts.first, last = parts.last ?? "", middle = parts.count == 3 ? parts[parts.startIndex + 1] : ""
        switch parts.count {
        case 2 where first == "albums":
            if let album = Self.albums.first(where: { $0.id == last }) { return Self.json(Self.albumJSON(album)) }
        case 3 where first == "albums" && last == "tracks":
            if let album = Self.albums.first(where: { $0.id == middle }) { return Self.page(album.songs.indices.map { Self.trackJSON(album, $0) }, request.query) }
        case 2 where first == "artists":
            if Self.artists.contains(where: { $0.id == last }) { return Self.json(Self.artistJSON(last)) }
        case 3 where first == "artists" && last == "albums":
            let singles = request.query["filter"] == "EPSANDSINGLES"
            let albums = Self.albums.filter { $0.artist == middle && ($0.type != "ALBUM") == singles }
            return Self.page(albums.map(Self.albumJSON), request.query)
        case 3 where first == "artists" && last == "toptracks":
            let tracks = Self.allTracks.filter { "\(($0["artist"] as? [String: Any])?["id"] ?? "")" == middle }
            return Self.page(Array(tracks.prefix(Int(request.query["limit"] ?? "10") ?? 10)), request.query)
        case 3 where first == "playlists" && last == "items":
            if let list = lock.withLock({ self.lists }).first(where: { $0.uuid == middle }) {
                let tracks = Self.allTracks
                let items: [Any] = list.tracks.compactMap { id in tracks.first { "\($0["id"]!)" == id }.map { ["type": "track", "item": $0] } }
                return Self.page(items, request.query)
            }
        case 3 where first == "tracks" && last == "playbackinfopostpaywall":
            return playback(middle, asked: request.query["audioquality"] ?? "LOSSLESS")
        default:
            break
        }
        return Self.json(["status": 404, "subStatus": 2001, "userMessage": "The requested resource could not be found"], status: 404)
    }

    /// How TIDAL answers a request to play: Max as DASH FLAC, Lossless as one FLAC file, High as AAC; the Atmos stand-in as DASH
    /// E-AC-3 whatever is asked; the protected song as an encrypted file at every tier.
    private func playback(_ trackID: String, asked: String) -> VespertineUPnP.HTTPResponse {
        guard let set = Self.set(of: trackID) else {
            return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Asset is not available in your region"], status: 404)
        }
        let order = ["LOW", "HIGH", "LOSSLESS", "HI_RES_LOSSLESS"]
        let best = Self.quality(set).api
        let tier = order[min(order.firstIndex(of: asked) ?? 2, order.firstIndex(of: best) ?? 2)]
        var body: [String: Any] = ["trackId": Int(trackID)!, "assetPresentation": "FULL", "audioMode": set == "atmos" ? "DOLBY_ATMOS" : "STEREO",
                                   "audioQuality": tier, "manifestHash": "qa", "trackReplayGain": -8.5, "trackPeakAmplitude": 0.42,
                                   "albumReplayGain": -8.5, "albumPeakAmplitude": 0.42]
        func bts(_ codec: String, _ mime: String, _ file: String, encryption: String = "NONE") {
            var manifest: [String: Any] = ["mimeType": mime, "codecs": codec, "encryptionType": encryption, "urls": ["\(base)/media/\(file)"]]
            if encryption != "NONE" { manifest["keyId"] = "cWEtZGVtby1rZXk=" }
            body["manifestMimeType"] = "application/vnd.tidal.bts"
            body["manifest"] = try! JSONSerialization.data(withJSONObject: manifest).base64EncodedString()
        }
        func dash(_ dir: String) {
            let text = (try? String(contentsOf: media.appending(path: "\(dir)/manifest.mpd"), encoding: .utf8)) ?? ""
            let mpd = text.replacingOccurrences(of: "initialization=\"init.mp4\"", with: "initialization=\"\(base)/media/\(dir)/init.mp4\"")
                .replacingOccurrences(of: "media=\"segment-$Number$.m4s\"", with: "media=\"\(base)/media/\(dir)/segment-$Number$.m4s\"")
            body["manifestMimeType"] = "application/dash+xml"
            body["manifest"] = Data(mpd.utf8).base64EncodedString()
        }
        switch (set, tier) {
        case ("atmos", _):
            body["audioQuality"] = "LOSSLESS"
            dash("atmos")
        case ("protected", _):
            bts("flac", "audio/flac", "cd/song.flac", encryption: "OLD_AES")
        case (_, "HI_RES_LOSSLESS"):
            body["bitDepth"] = 24
            body["sampleRate"] = set == "hires192" ? 192_000 : 96_000
            dash(set)
        case (_, "LOSSLESS"):
            body["bitDepth"] = 16
            body["sampleRate"] = 44_100
            bts("flac", "audio/flac", "cd/song.flac")
        default:
            bts("mp4a.40.2", "audio/mp4", "aac/song.m4a")
        }
        return Self.json(body)
    }

    private func mediaFile(_ request: VespertineUPnP.HTTPRequest) -> VespertineUPnP.HTTPResponse {
        let relative = String(request.path.dropFirst("/media/".count))
        guard !relative.contains(".."), let data = try? Data(contentsOf: media.appending(path: relative)) else { return .status(404) }
        let type = relative.hasSuffix(".flac") ? "audio/flac" : (relative.hasSuffix(".m4a") ? "audio/mp4" : "video/mp4")
        if let header = request.headers["range"], let part = Self.range(header, count: data.count) {
            return VespertineUPnP.HTTPResponse(status: 206, headers: [("Content-Type", type), ("Content-Length", "\(part.count)"), ("Accept-Ranges", "bytes"),
                                                       ("Content-Range", "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)")],
                                body: .data(data.subdata(in: part)))
        }
        return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Type", type), ("Content-Length", "\(data.count)"), ("Accept-Ranges", "bytes")], body: .data(data))
    }

    /// Covers and pictures: /images/c0de/0003/…/320x320.jpg is covers/3.jpg.
    private func image(_ path: String) -> VespertineUPnP.HTTPResponse {
        let parts = path.split(separator: "/")
        guard parts.count > 2, let number = Int(parts[1].dropFirst(4)),
              let data = try? Data(contentsOf: media.appending(path: "covers/\(number).jpg")) else { return .status(404) }
        return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Content-Length", "\(data.count)")], body: .data(data))
    }

    // MARK: Pieces

    private static func json(_ object: Any, status: Int = 200) -> VespertineUPnP.HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return VespertineUPnP.HTTPResponse(status: status, headers: [("Content-Type", "application/json"), ("Content-Length", "\(data.count)")], body: .data(data))
    }

    private static func page(_ items: [Any], _ query: [String: String]) -> VespertineUPnP.HTTPResponse {
        let limit = Int(query["limit"] ?? "50") ?? 50, offset = Int(query["offset"] ?? "0") ?? 0
        return json(["limit": limit, "offset": offset, "totalNumberOfItems": items.count, "items": Array(items.dropFirst(offset).prefix(limit))])
    }

    private static func form(_ body: Data) -> [String: String] {
        var form: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { form[kv[0]] = kv[1] }
        }
        return form
    }

    private static func range(_ header: String, count: Int) -> Range<Int>? {
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let start = Int(parts[0]), start < count else { return nil }
        let end = parts[1].isEmpty ? count - 1 : min(count - 1, Int(parts[1]) ?? count - 1)
        return end >= start ? start..<end + 1 : nil
    }
}

// MARK: - This fork's routes

nonisolated extension TidalDemoServer {
    /// Mixes and their covers, Track Radio, a song with its credits and lyrics, and playlist writes with etags (412 when the
    /// etag sent isn't the playlist's), for this fork's pages; nil for everything else.
    private func forkAPI(_ request: VespertineUPnP.HTTPRequest, route: String, user: String) -> VespertineUPnP.HTTPResponse? {
        let parts = route.split(separator: "/").map(String.init)
        let tracks = Self.allTracks
        func track(_ id: String) -> [String: Any]? { tracks.first { "\($0["id"]!)" == id } }
        switch (request.method, parts.count) {
        case ("GET", 3) where route == "\(user)/mixes":
            func mix(_ id: String, _ title: String, _ subtitle: String, _ cover: Int) -> [String: Any] {
                ["id": id, "title": title, "subTitle": subtitle, "mixType": "MIX",
                 "images": ["SMALL": ["width": 320, "height": 320, "url": "\(base)/images/c0de\(String(format: "%04d", cover))/mix/320x320.jpg"],
                            "MEDIUM": ["width": 640, "height": 640, "url": "\(base)/images/c0de\(String(format: "%04d", cover))/mix/640x640.jpg"]]]
            }
            return Self.page([mix("0001demo", "My Mix 1", "The Vesper Quartet, Lumen Fields and more", 1),
                              mix("0002demo", "Daily Discovery", "Nora Halvorsen and more", 5),
                              mix("0003demo", "New Arrivals", "Lumen Fields", 4)], request.query)
        case ("GET", 3) where parts[0] == "mixes" && parts[2] == "items":
            let ids: [String] = switch parts[1] {
            case "0001demo": ["9990101", "9990301", "9990202", "9990401", "9990102"]
            case "0002demo": ["9990501", "9990502", "9990601", "9990302"]
            case "0003demo": ["9990401", "9990402"]
            default: []
            }
            guard !ids.isEmpty else { return nil }
            return Self.page(ids.compactMap(track).map { ["type": "track", "item": $0] }, request.query)
        case ("GET", 3) where parts[0] == "tracks" && parts[2] == "radio":
            guard track(parts[1]) != nil else { return nil }
            return Self.page(tracks.filter { "\($0["id"]!)" != parts[1] }.reversed(), request.query)
        case ("GET", 3) where parts[0] == "tracks" && parts[2] == "credits":
            guard track(parts[1]) != nil else { return nil }
            return Self.json([["type": "Composer", "contributors": [["name": "Ada Vesper", "id": 1]]],
                              ["type": "Producer", "contributors": [["name": "Lumen Fields"], ["name": "Nora Halvorsen"]]],
                              ["type": "Mastering Engineer", "contributors": [["name": "A. Fictional"]]]])
        case ("GET", 3) where parts[0] == "tracks" && parts[2] == "lyrics":
            guard let found = track(parts[1]) else { return nil }
            return Self.json(["trackId": Int(parts[1])!, "lyrics": "\(found["title"]!)\n\nLanterns low over the water,\nthe brass at rest, the evening long.\n(Fictional lyrics for the demo.)"])
        case ("GET", 2) where parts[0] == "tracks":
            return track(parts[1]).map { Self.json($0) }
        case ("POST", 3) where route == "\(user)/playlists":
            let form = Self.form(request.body)
            let uuid = UUID().uuidString.lowercased()
            lock.withLock { lists.append((uuid, form["title"] ?? "Untitled", true, [], 1)) }
            return Self.json(["uuid": uuid, "title": form["title"] ?? "Untitled", "numberOfTracks": 0])
        case (_, 2...4) where parts[0] == "playlists":
            return playlistWrite(request, parts: parts)
        default:
            return nil
        }
    }

    private func playlistWrite(_ request: VespertineUPnP.HTTPRequest, parts: [String]) -> VespertineUPnP.HTTPResponse? {
        let uuid = parts[1]
        return lock.withLock { () -> VespertineUPnP.HTTPResponse? in
            guard let i = lists.firstIndex(where: { $0.uuid == uuid }) else {
                return request.method == "GET" && parts.count == 3 ? nil : Self.json(["status": 404, "subStatus": 2001, "userMessage": "Playlist not found"], status: 404)
            }
            let etag = "\"\(lists[i].etag)\""
            if request.method == "GET" {
                guard parts.count == 2 else { return nil }
                let body = (try? JSONSerialization.data(withJSONObject: ["uuid": uuid, "title": lists[i].title, "numberOfTracks": lists[i].tracks.count])) ?? Data()
                return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Type", "application/json"), ("Content-Length", "\(body.count)"), ("ETag", etag)], body: .data(body))
            }
            guard request.headers["if-none-match"] == etag else {
                return Self.json(["status": 412, "subStatus": 4005, "userMessage": "The playlist has changed"], status: 412)
            }
            let form = Self.form(request.body)
            switch (request.method, parts.count) {
            case ("POST", 2): lists[i].title = form["title"] ?? lists[i].title
            case ("DELETE", 2): lists.remove(at: i); return VespertineUPnP.HTTPResponse(status: 204, headers: [("Content-Length", "0")])
            case ("POST", 3) where parts[2] == "items":
                lists[i].tracks += (form["trackIds"] ?? "").split(separator: ",").map(String.init).filter { id in Self.allTracks.contains { "\($0["id"]!)" == id } }
            case ("DELETE", 4) where parts[2] == "items":
                guard let index = Int(parts[3]), lists[i].tracks.indices.contains(index) else { return .status(400) }
                lists[i].tracks.remove(at: index)
            case ("POST", 4) where parts[2] == "items":
                guard let from = Int(parts[3]), let to = form["toIndex"].flatMap(Int.init), lists[i].tracks.indices.contains(from) else { return .status(400) }
                let moved = lists[i].tracks.remove(at: from)
                lists[i].tracks.insert(moved, at: min(max(0, to), lists[i].tracks.count))
            default:
                return .status(405)
            }
            lists[i].etag += 1
            return VespertineUPnP.HTTPResponse(status: 200, headers: [("Content-Length", "0"), ("ETag", "\"\(lists[i].etag)\"")])
        }
    }
}
