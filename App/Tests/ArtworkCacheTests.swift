//
// Vespertine: TIDAL row artwork uses the shared cache, asks for a small served size, and shares one in-flight request.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL artwork cache", .serialized) @MainActor
struct ArtworkCacheTests {
    /// A valid 1×1 PNG. The cache only needs to prove it decoded; the view scales it.
    private nonisolated static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGMIqIj6DwAEYAIi3y2IiwAAAABJRU5ErkJggg==")!

    private nonisolated static func response(_ url: URL, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    @Test("Switched off, TIDAL artwork makes no request")
    func disabled() async {
        let requests = Locked(0)
        let cache = ArtworkCache { url in
            requests.withLock { $0 += 1 }
            return (Self.pixel, Self.response(url))
        }
        #expect(await cache.image("tidal:ab-cd", size: 160) == nil)
        #expect(requests.withLock { $0 } == 0)
    }

    @Test("A row thumbnail asks for 160 px and the second row uses the memory cache")
    func smallCoverIsCached() async throws {
        let requests = Locked<[URL]>([])
        let cache = ArtworkCache { url in
            requests.withLock { $0.append(url) }
            return (Self.pixel, Self.response(url))
        }
        cache.fetchesTidalCovers = true
        #expect(await cache.image("tidal:ab-cd", size: 160) != nil)
        #expect(await cache.image("tidal:ab-cd", size: 160) != nil)
        let sent = requests.withLock { $0 }
        #expect(sent == [TidalCatalog.coverURL("ab-cd", size: 160)])
        #expect(cache.cached("tidal:ab-cd", size: 160) != nil)
    }

    @Test("Local row artwork loads from the disk-backed ArtworkStore and is cached")
    func localArtwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-artwork-cache-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArtworkStore(directory: root)
        let key = try #require(store.store(Self.pixel))
        let cache = ArtworkCache()
        cache.store = store
        #expect(await cache.image(key, size: 160) != nil)
        #expect(await cache.image(key, size: 160) != nil)
        #expect(cache.cached(key, size: 160) != nil)
    }

    @Test("Rows from one album share a single in-flight cover request")
    func concurrentRowsCoalesce() async {
        let requests = Locked(0)
        let cache = ArtworkCache { url in
            requests.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(100))
            return (Self.pixel, Self.response(url))
        }
        cache.fetchesTidalCovers = true
        async let first = cache.image("tidal:ab-cd", size: 160)
        async let second = cache.image("tidal:ab-cd", size: 160)
        async let third = cache.image("tidal:ab-cd", size: 160)
        let images = await [first, second, third]
        #expect(images.allSatisfy { $0 != nil })
        #expect(requests.withLock { $0 } == 1)
    }

    @Test("A failed cover is not cached negatively and can be retried")
    func failureCanRetry() async throws {
        let requests = Locked(0)
        let cache = ArtworkCache { url in
            let attempt = requests.withLock { $0 += 1; return $0 }
            return (Self.pixel, Self.response(url, status: attempt == 1 ? 503 : 200))
        }
        cache.fetchesTidalCovers = true
        #expect(await cache.image("tidal:ab-cd", size: 160) == nil)
        #expect(cache.cached("tidal:ab-cd", size: 160) == nil)
        #expect(await cache.image("tidal:ab-cd", size: 160) != nil)
        #expect(requests.withLock { $0 } == 2)
    }

    @Test("Bytes that are not an image are not cached")
    func invalidImageCanRetry() async {
        let requests = Locked(0)
        let cache = ArtworkCache { url in
            requests.withLock { $0 += 1 }
            return (Data("not an image".utf8), Self.response(url))
        }
        cache.fetchesTidalCovers = true
        #expect(await cache.image("tidal:ab-cd", size: 160) == nil)
        #expect(await cache.image("tidal:ab-cd", size: 160) == nil)
        #expect(requests.withLock { $0 } == 2)
    }
}
