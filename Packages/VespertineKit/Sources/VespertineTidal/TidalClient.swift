//
// Vespertine: TIDAL (unofficial, beta). The requests TIDAL's private API (api.tidal.com/v1) is sent: the account's
// favorites and playlists, search, album and artist pages, hearts, and covers. Each carries the account's token in a header
// and its country in the query, goes through the provider's one gate at the priority of whoever is waiting, and is sent
// again once with a fresh token when TIDAL turns the token down.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineStreaming

/// A refusal of TIDAL's API, with its own status and words.
public struct TidalRefusal: Error, Sendable, Equatable {
    public var status: Int
    /// TIDAL's finer code (`subStatus`), when it gave one.
    public var subStatus: Int?
    public var message: String?

    /// Token problems TIDAL names: the token is unknown, expired, or was revoked.
    static let tokenSubStatuses: Set<Int> = [11001, 11002, 11003]

    init(status: Int, data: Data) {
        self.status = status
        let answer = try? TidalJSON.object(data)
        subStatus = answer.flatMap { TidalJSON.int($0["subStatus"]) ?? TidalJSON.int($0["sub_status"]) }
        message = answer.flatMap { TidalJSON.string($0["userMessage"]) ?? TidalJSON.string($0["description"]) }
            .map { String($0.prefix(300)) }
    }

    init(status: Int, subStatus: Int? = nil, message: String? = nil) {
        self.status = status
        self.subStatus = subStatus
        self.message = message
    }

    /// A 401 about the token itself, which a fresh token may get past; any other 401 is about the account or the asset.
    var isTokenProblem: Bool { status == 401 && (subStatus == nil || Self.tokenSubStatuses.contains(subStatus!)) }

    /// The sentence the listener reads.
    public var asStreamingError: StreamingError {
        if isTokenProblem { return .signedOut }
        if let message, !message.isEmpty { return .server(message) }
        return .status(status)
    }
}

struct TidalClient: Sendable {
    /// What TIDAL allows on one page of a list.
    static let pageSize = 100
    /// More pages than any listener's collection has: a server that never ends a list is not followed for ever.
    static let maximumPages = 500

    let auth: TidalAuth
    let http: TidalHTTP
    let endpoints: TidalEndpoints

    // MARK: Requests

    enum Method: String { case get = "GET", post = "POST", delete = "DELETE" }

    /// One request of the API, sent again once with a fresh token if TIDAL turns the token down. `path` is relative to the
    /// API's address and made only of ids that were checked.
    func data(_ method: Method = .get, _ path: String, _ items: [(String, String)] = [], form: [(String, String)]? = nil,
              _ priority: RequestPriority) async throws -> Data {
        var credential = try await auth.current(priority)
        var turnedDown = false
        while true {
            guard let token = credential.accessToken else { throw StreamingError.signedOut }
            var request = URLRequest(url: TidalHTTP.url(endpoints.api.appending(path: path), items + [("countryCode", credential.countryCode)]),
                                     cachePolicy: .reloadIgnoringLocalCacheData)
            if let form {
                request = TidalHTTP.form(request.url!, form)
            }
            request.httpMethod = method.rawValue
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await http.send(request, priority, secrets: credential.secrets)
            if (200..<300).contains(response.statusCode) { return data }
            let refusal = TidalRefusal(status: response.statusCode, data: data)
            if refusal.isTokenProblem, !turnedDown {
                turnedDown = true
                credential = try await auth.turnedDown(token, priority)
                continue
            }
            throw refusal
        }
    }

    /// A GET of TIDAL's public API (version 2, JSON:API), with the account's token, sent again once with a fresh token if TIDAL
    /// turns the token down.
    func openAPI(_ path: String, _ items: [(String, String)], _ priority: RequestPriority) async throws -> Data {
        try await authorized(priority) { token in
            var request = URLRequest(url: TidalHTTP.url(endpoints.openAPI.appending(path: path), items), cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
            return request
        }
    }

    /// A FairPlay licence from TIDAL's licence server: the key request (SPC) in, the content key (CKC) out, with the account's
    /// token and the song's playback session, as TIDAL's own player asks.
    func licence(_ url: URL, body: Data, sessionID: String) async throws -> Data {
        try await authorized(.playback) { token in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(sessionID, forHTTPHeaderField: "X-Tidal-Streaming-Session-Id")
            return request
        }
    }

    /// Sends the request `make` builds with the account's token; a 401 about the token gets one more try with a fresh one.
    private func authorized(_ priority: RequestPriority, _ make: (String) -> URLRequest) async throws -> Data {
        var credential = try await auth.current(priority)
        var turnedDown = false
        while true {
            guard let token = credential.accessToken else { throw StreamingError.signedOut }
            let (data, response) = try await http.send(make(token), priority, secrets: credential.secrets)
            if (200..<300).contains(response.statusCode) { return data }
            let refusal = TidalRefusal(status: response.statusCode, data: data)
            if refusal.isTokenProblem, !turnedDown {
                turnedDown = true
                credential = try await auth.turnedDown(token, priority)
                continue
            }
            throw refusal
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ path: String, _ items: [(String, String)] = [], _ priority: RequestPriority) async throws -> T {
        let data = try await data(.get, path, items, priority)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw StreamingError.malformedAnswer
        }
    }

    /// Every item of a list TIDAL answers a page at a time. A page that brings nothing new, or the same items as the page
    /// before, ends the walk, so a server that answers the same page whatever the offset is not followed for ever.
    /// `unique`: an item already found is left out (false for a playlist, which may hold a song twice).
    func all<Item: Decodable & Sendable>(_ type: Item.Type, _ path: String, _ items: [(String, String)] = [], _ priority: RequestPriority,
                                          id: (Item) -> String, unique: Bool = true, progress: (Int) -> Void = { _ in }) async throws -> [Item] {
        var found: [Item] = []
        var seen = Set<String>()
        var previous: [String] = []
        var offset = 0
        for _ in 0..<Self.maximumPages {
            try Task.checkCancellation()
            let page = try await decode(TidalPage<Item>.self, path, items + [("limit", "\(Self.pageSize)"), ("offset", "\(offset)")], priority)
            let ids = page.items.map(id)
            if !ids.isEmpty, ids == previous { break }
            previous = ids
            var fresh = 0
            for (item, key) in zip(page.items, ids) where seen.insert(key).inserted || !unique {
                found.append(item)
                fresh += 1
            }
            progress(found.count)
            offset += page.items.count
            // A server may send fewer than asked on a page and still have more: its count says when the list ends.
            if fresh == 0 { break }
            if let total = page.totalNumberOfItems {
                if offset >= total { break }
            } else if page.items.count < Self.pageSize {
                break
            }
        }
        return found
    }

    // MARK: The account's collection

    private func user(_ credential: TidalCredential) throws -> String {
        guard TidalID.isNumeric(credential.userID) else { throw StreamingError.malformedAnswer }
        return "users/\(credential.userID)"
    }

    private func userPath(_ rest: String, _ priority: RequestPriority) async throws -> String {
        "\(try user(try await auth.current(priority)))/\(rest)"
    }

    /// The tracks the account has hearted, newest first.
    func favoriteTracks(_ priority: RequestPriority = .sync, progress: (Int) -> Void = { _ in }) async throws -> [TidalTrack] {
        try await all(TidalFavorite<TidalTrack>.self, try await userPath("favorites/tracks", priority),
                      [("order", "DATE"), ("orderDirection", "DESC")], priority, id: \.item.id.value, progress: progress).map(\.item)
    }

    func favoriteAlbums(_ priority: RequestPriority = .sync) async throws -> [TidalAlbum] {
        try await all(TidalFavorite<TidalAlbum>.self, try await userPath("favorites/albums", priority),
                      [("order", "DATE"), ("orderDirection", "DESC")], priority, id: \.item.id.value).map(\.item)
    }

    func favoriteArtists(_ priority: RequestPriority = .browsing) async throws -> [TidalArtist] {
        try await all(TidalFavorite<TidalArtist>.self, try await userPath("favorites/artists", priority), [], priority, id: \.item.id.value).map(\.item)
    }

    /// The account's own playlists and the ones it has hearted, each once.
    func playlists(_ priority: RequestPriority = .sync) async throws -> [TidalPlaylist] {
        let own = try await all(TidalPlaylist.self, try await userPath("playlists", priority), [], priority, id: \.uuid)
        let hearted = try await all(TidalFavorite<TidalPlaylist>.self, try await userPath("favorites/playlists", priority), [], priority,
                                    id: \.item.uuid).map(\.item)
        var seen = Set<String>()
        return (own + hearted).filter { TidalID.isUUID($0.uuid) && seen.insert($0.uuid).inserted }
    }

    /// A playlist's tracks in order; its videos are left out.
    func playlistTracks(_ uuid: String, _ priority: RequestPriority = .sync) async throws -> [TidalTrack] {
        guard TidalID.isUUID(uuid) else { throw StreamingError.malformedAnswer }
        return try await all(TidalPlaylistItem.self, "playlists/\(uuid)/items", [], priority, id: { $0.item?.id.value ?? "video" }, unique: false)
            .compactMap(\.item)
    }

    /// Hearts or un-hearts a track on the account.
    func setFavorite(_ favorite: Bool, trackID: String, _ priority: RequestPriority = .browsing) async throws {
        guard TidalID.isNumeric(trackID) else { throw StreamingError.malformedAnswer }
        if favorite {
            _ = try await data(.post, try await userPath("favorites/tracks", priority), form: [("trackIds", trackID), ("onArtifactNotFound", "FAIL")], priority)
        } else {
            _ = try await data(.delete, try await userPath("favorites/tracks/\(trackID)", priority), [], priority)
        }
    }

    /// Hearts or un-hearts an album on the account.
    func setFavorite(_ favorite: Bool, albumID: String, _ priority: RequestPriority = .browsing) async throws {
        guard TidalID.isNumeric(albumID) else { throw StreamingError.malformedAnswer }
        if favorite {
            _ = try await data(.post, try await userPath("favorites/albums", priority), form: [("albumIds", albumID), ("onArtifactNotFound", "FAIL")], priority)
        } else {
            _ = try await data(.delete, try await userPath("favorites/albums/\(albumID)", priority), [], priority)
        }
    }

    // MARK: The catalogue

    func search(_ text: String, limit: Int, _ priority: RequestPriority = .browsing) async throws -> TidalSearchResult {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return TidalSearchResult() }
        let answer = try await decode(TidalSearchAnswer.self, "search", [("query", query), ("types", "ARTISTS,ALBUMS,TRACKS,PLAYLISTS"),
                                                                         ("limit", "\(max(1, min(limit, 100)))"), ("offset", "0")], priority)
        return TidalSearchResult(tracks: answer.tracks?.items ?? [], albums: answer.albums?.items ?? [],
                                 artists: answer.artists?.items ?? [], playlists: answer.playlists?.items ?? [])
    }

    func track(_ id: String, _ priority: RequestPriority = .browsing) async throws -> TidalTrack {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await decode(TidalTrack.self, "tracks/\(id)", [], priority)
    }

    func album(_ id: String, _ priority: RequestPriority = .browsing) async throws -> TidalAlbum {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await decode(TidalAlbum.self, "albums/\(id)", [], priority)
    }

    func albumTracks(_ id: String, _ priority: RequestPriority = .browsing) async throws -> [TidalTrack] {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await all(TidalTrack.self, "albums/\(id)/tracks", [], priority, id: \.id.value)
    }

    func artist(_ id: String, _ priority: RequestPriority = .browsing) async throws -> TidalArtist {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await decode(TidalArtist.self, "artists/\(id)", [], priority)
    }

    /// An artist's albums (`filter`: nil for albums, "EPSANDSINGLES" or "COMPILATIONS").
    func artistAlbums(_ id: String, filter: String? = nil, _ priority: RequestPriority = .browsing) async throws -> [TidalAlbum] {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await all(TidalAlbum.self, "artists/\(id)/albums", filter.map { [("filter", $0)] } ?? [], priority, id: \.id.value)
    }

    func artistTopTracks(_ id: String, limit: Int = 10, _ priority: RequestPriority = .browsing) async throws -> [TidalTrack] {
        guard TidalID.isNumeric(id) else { throw StreamingError.malformedAnswer }
        return try await decode(TidalPage<TidalTrack>.self, "artists/\(id)/toptracks", [("limit", "\(max(1, min(limit, 100)))")], priority).items
    }

    // MARK: Covers

    /// The address of a cover or picture by its UUID ("1a2b-…" becomes "1a2b/…"), at `size` pixels square.
    func imageURL(_ uuid: String, size: Int = 1280) throws -> URL {
        guard TidalID.isUUID(uuid) else { throw StreamingError.malformedAnswer }
        return endpoints.images.appending(path: uuid.replacingOccurrences(of: "-", with: "/")).appending(path: "\(size)x\(size).jpg")
    }

    /// A cover's bytes. Covers need no token, so none is sent.
    func image(_ uuid: String, size: Int = 1280, _ priority: RequestPriority = .sync) async throws -> Data {
        let request = URLRequest(url: try imageURL(uuid, size: size), cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await http.send(request, priority)
        guard response.statusCode == 200 else { throw StreamingError.status(response.statusCode) }
        guard !data.isEmpty, response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("image/") != false else {
            throw StreamingError.malformedAnswer
        }
        return data
    }
}
