//
// Vespertine (this fork): writes to the TIDAL account: hearts, and playlist creation and edits. One request each (a playlist's
// after reading its etag, so TIDAL refuses the write with 412 when the playlist changed in between), through the provider's
// request gate. Queueing, retrying and conflicts are the sync queue's (TidalSyncQueue).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineLibrary
import VespertineStreaming

public enum FavoriteKind: String, Sendable, Codable, CaseIterable {
    case track, album
}

/// TIDAL gave no etag for a playlist, so a write to it can't be made safely; tried again later.
public struct TidalMissingETag: Error, Sendable, Equatable {
    public var playlist: String
}

public struct TidalWriter: Sendable {
    let client: TidalClient

    init(client: TidalClient) { self.client = client }

    public init(provider: TidalProvider) { client = provider.client }

    // MARK: Hearts

    public func setFavorite(_ on: Bool, kind: FavoriteKind, id: String) async throws {
        switch kind {
        case .track: try await client.setFavorite(on, trackID: id, .browsing)
        case .album: try await client.setFavorite(on, albumID: id, .browsing)
        }
    }

    // MARK: Playlists

    /// A new, empty playlist of the account's. TIDAL answers with the playlist (or wraps it in `data`); only its uuid is relied on.
    public func createPlaylist(title: String, description: String) async throws -> String {
        let user = try await client.userID(.browsing)
        let (data, _) = try await client.exchange(.post, "users/\(user)/playlists", form: [("title", title), ("description", description)], .browsing)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let inner = (object?["data"] as? [String: Any]) ?? object
        let uuid = (inner?["uuid"] as? String) ?? (object?["uuid"] as? String)
            ?? (object?["trn"] as? String).flatMap { $0.split(separator: ":").last.map(String.init) }
        guard let uuid, TidalID.isUUID(uuid) else { throw StreamingError.malformedAnswer }
        return uuid
    }

    public func edit(_ uuid: String, title: String, description: String) async throws {
        try await write(.post, "playlists/\(uuid)", form: [("title", title), ("description", description)], uuid: uuid)
    }

    public func add(trackIDs: [String], to uuid: String) async throws {
        guard trackIDs.allSatisfy(TidalID.isNumeric) else { throw StreamingError.malformedAnswer }
        try await write(.post, "playlists/\(uuid)/items", form: [("trackIds", trackIDs.joined(separator: ",")), ("onDupes", "ADD")], uuid: uuid)
    }

    public func remove(index: Int, from uuid: String) async throws {
        try await write(.delete, "playlists/\(uuid)/items/\(index)", items: [("order", "INDEX"), ("orderDirection", "ASC")], uuid: uuid)
    }

    public func move(from: Int, to: Int, in uuid: String) async throws {
        try await write(.post, "playlists/\(uuid)/items/\(from)", form: [("toIndex", String(to))], uuid: uuid)
    }

    public func delete(_ uuid: String) async throws {
        try await write(.delete, "playlists/\(uuid)", uuid: uuid)
    }

    /// The account's playlist as it is now, by TIDAL id, in order.
    public func playlistTrackIDs(_ uuid: String) async throws -> [String] {
        try await client.playlistTracks(uuid, .browsing).map(\.id.value)
    }

    /// The account's playlist as it is now, for the library.
    public func playlistSongs(_ uuid: String) async throws -> [StreamedSong] {
        try await client.playlistTracks(uuid, .browsing).filter(\.isStreamable).map { $0.song() }
    }

    /// The first song TIDAL lists for `isrc` that it can stream; nil when there is none, or no ISRC to ask for (nothing is sent
    /// then). For a local song added to a TIDAL playlist, which takes TIDAL songs only.
    public func song(forISRC isrc: String?) async throws -> StreamedSong? {
        let code = (isrc ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty, code.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        struct Answer: Decodable { var items: [TidalTrack] }
        let answer = try await client.decode(Answer.self, "tracks", [("isrc", code)], .browsing)
        return answer.items.first(where: \.isStreamable)?.song()
    }

    /// The playlist's current etag, then one write that carries it.
    private func write(_ method: TidalClient.Method, _ path: String, items: [(String, String)] = [], form: [(String, String)]? = nil,
                       uuid: String) async throws {
        guard TidalID.isUUID(uuid) else { throw StreamingError.malformedAnswer }
        let (_, head) = try await client.exchange(.get, "playlists/\(uuid)", [], .browsing)
        guard let etag = head.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else { throw TidalMissingETag(playlist: uuid) }
        _ = try await client.exchange(method, path, items, form: form, headers: [("If-None-Match", etag)], .browsing)
    }
}

extension TidalClient {
    /// The signed-in account's TIDAL user id.
    func userID(_ priority: RequestPriority) async throws -> String {
        let credential = try await auth.current(priority)
        guard TidalID.isNumeric(credential.userID) else { throw StreamingError.malformedAnswer }
        return credential.userID
    }

    /// One request of the API with extra headers, answered with its headers too; sent again once with a fresh token if TIDAL
    /// turns the token down. Anything but a 2xx is thrown as a `TidalRefusal`.
    func exchange(_ method: Method, _ path: String, _ items: [(String, String)] = [], form: [(String, String)]? = nil,
                  headers: [(String, String)] = [], _ priority: RequestPriority) async throws -> (Data, HTTPURLResponse) {
        var credential = try await auth.current(priority)
        var turnedDown = false
        while true {
            guard let token = credential.accessToken else { throw StreamingError.signedOut }
            var request = URLRequest(url: TidalHTTP.url(endpoints.api.appending(path: path), items + [("countryCode", credential.countryCode)]),
                                     cachePolicy: .reloadIgnoringLocalCacheData)
            if let form { request = TidalHTTP.form(request.url!, form) }
            request.httpMethod = method.rawValue
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await http.send(request, priority, secrets: credential.secrets)
            if (200..<300).contains(response.statusCode) { return (data, response) }
            let refusal = TidalRefusal(status: response.statusCode, data: data)
            if refusal.isTokenProblem, !turnedDown {
                turnedDown = true
                credential = try await auth.turnedDown(token, priority)
                continue
            }
            throw refusal
        }
    }
}
