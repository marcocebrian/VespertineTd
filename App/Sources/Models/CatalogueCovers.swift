//
// Vespertine: TIDAL (unofficial, beta). Covers of songs played straight from a catalogue page (an album that isn't in My
// Collection, an artist, a search). Nothing in the library has their pictures, so Now Playing, the transport, Up Next and
// the phone showed none. When such songs start, each distinct cover is fetched once from TIDAL (the song that starts first
// leads), kept in memory only (`ArtworkCache.keepInMemory`, never the artwork store: catalogue pages write nothing), and
// found by the song's location.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Observation
import VespertineLibrary

@Observable
@MainActor
final class CatalogueCovers {
    /// A song's location → the in-memory key of its cover.
    private(set) var keys: [String: String] = [:]
    /// A TIDAL cover id → its in-memory key, so a cover is fetched once while its picture is still kept.
    @ObservationIgnored private var byCover: [String: String] = [:]
    /// Covers fetched for one start at most (a search can list many albums; the first ones are the ones heard soon).
    static let coversPerStart = 24

    func key(for track: Track) -> String? { keys[track.location] }

    /// Fetches the covers of `songs` (played as `tracks`, in the same order), from the one at `startAt` on and then those
    /// before it, each cover once. `fetch` gives a cover's bytes, or nil when TIDAL sends none.
    func remember(_ songs: [StreamedSong], as tracks: [Track], startAt: Int = 0, fetch: @escaping (String) async -> Data?) async {
        let pairs = Array(zip(songs, tracks))
        guard !pairs.isEmpty else { return }
        let start = min(max(0, startAt), pairs.count - 1)
        var order: [String] = []
        var locations: [String: [String]] = [:]
        for (song, track) in pairs[start...] + pairs[..<start] {
            guard let cover = song.coverArt, !cover.isEmpty else { continue }
            if locations[cover] == nil { order.append(cover) }
            locations[cover, default: []].append(track.location)
        }
        for cover in order.prefix(Self.coversPerStart) {
            let key: String
            if let kept = byCover[cover], ArtworkCache.shared.cached(kept, size: 0) != nil {
                key = kept
            } else {
                guard let data = await fetch(cover), let image = NSImage(data: data), image.isValid else { continue }
                key = ArtworkCache.shared.keepInMemory(image)
                byCover[cover] = key
            }
            for location in locations[cover] ?? [] where keys[location] != key { keys[location] = key }
        }
    }
}
