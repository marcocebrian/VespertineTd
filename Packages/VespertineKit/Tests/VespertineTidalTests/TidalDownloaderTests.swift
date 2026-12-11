//
// Vespertine (this fork): TIDAL downloads against the fake TIDAL. A song becomes a tagged FLAC file in Artist/Album with the
// source's frames untouched; an album or a playlist becomes its songs in order; a request to wait pauses and resumes; a cancel
// or a pause leaves no file; stale partial files go; names are safe.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL downloads", .serialized)
@MainActor
struct TidalDownloaderTests {
    struct Rig {
        let server: FakeTidal
        let core: StreamingCore
        let provider: TidalProvider
        let directory: URL
        var folder: URL { directory.appending(path: "Downloads", directoryHint: .isDirectory) }
    }

    private func rig() async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-downloads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: directory.appending(path: "library.sqlite"))
        let core = StreamingCore(database: database, credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        let account = try core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account) as? TidalProvider)
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))
        return Rig(server: server, core: core, provider: provider, directory: directory)
    }

    private func finish(_ rig: Rig, _ downloader: TidalDownloader? = nil) {
        downloader?.isPaused = true
        rig.core.setEnabled([])
        rig.server.stop()
        try? FileManager.default.removeItem(at: rig.directory)
    }

    private func downloader(_ rig: Rig, sleeps: Locked<[TimeInterval]> = Locked([])) -> TidalDownloader {
        let downloader = TidalDownloader(provider: rig.provider, folder: rig.folder,
                                         sleep: { seconds in sleeps.withLock { $0.append(seconds) } },
                                         random: { $0.lowerBound }, gate: ShareIOGate())
        downloader.readSize = 16 * 1024
        return downloader
    }

    /// Waits until nothing is left to do (or a few seconds pass).
    private func settle(_ downloader: TidalDownloader, seconds: Double = 10) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if !downloader.items.isEmpty, !downloader.isBusy { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A FLAC file's frames: everything after its metadata blocks.
    private func frames(_ data: Data) throws -> Data {
        #expect(data.prefix(4) == Data("fLaC".utf8))
        var offset = 4
        while true {
            let header = data[data.startIndex + offset]
            let length = Int(data[data.startIndex + offset + 1]) << 16 | Int(data[data.startIndex + offset + 2]) << 8 | Int(data[data.startIndex + offset + 3])
            offset += 4 + length
            if header & 0x80 != 0 { return data.suffix(from: data.startIndex + offset) }
        }
    }

    @Test("A song becomes a tagged FLAC in Artist/Album, its frames exactly TIDAL's")
    func downloadsASong() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let downloader = downloader(rig)
        defer { downloader.isPaused = true }
        let written = Locked<[URL]>([])
        downloader.onDownloaded = { url in written.withLock { $0.append(url) } }
        downloader.enqueue(songs: ["99900002"])
        await settle(downloader)

        let expected = rig.folder.appending(path: "The Vesper Quartet/Night Garden/1-02 Fireflies (Quartet Version).flac")
        #expect(downloader.items.map(\.state) == [.done(expected)])
        #expect(written.withLock { $0 } == [expected])
        let file = try Data(contentsOf: expected)
        let source = try Data(contentsOf: FakeTidal.fixture("dash/hires/source.flac"))
        #expect(try frames(file) == frames(source), "frames rewrapped, never re-encoded")

        let audio = try AudioFile(readingPropertiesAndMetadataFrom: expected)
        #expect(audio.metadata.title == "Fireflies (Quartet Version)")
        #expect(audio.metadata.isrc == "ZZVSP2600002", "the ISRC links the file to its TIDAL song")
        #expect(audio.metadata.albumTitle == "Night Garden")
        #expect(audio.metadata.trackNumber == 2)
        #expect((audio.metadata.additionalMetadata as? [String: Any])?["TIDAL_TRACK_ID"] as? String == "99900002")
        let leftovers = try FileManager.default.subpathsOfDirectory(atPath: rig.folder.path).filter { $0.hasSuffix(".partial") }
        #expect(leftovers.isEmpty)
    }

    @Test("A copy for analysis is the stream read whole into a temporary FLAC, its frames exactly TIDAL's; a stopped one leaves nothing")
    func analysisCopy() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let provider = rig.provider, folder = rig.directory.appending(path: "Analysis")
        let file = try await Task.detached { try provider.analysisCopy("99900002", ceiling: .max, in: folder, gate: ShareIOGate(), readSize: 16 * 1024) }.value
        let source = try Data(contentsOf: FakeTidal.fixture("dash/hires/source.flac"))
        #expect(try frames(Data(contentsOf: file)) == frames(source))
        try FileManager.default.removeItem(at: file)
        await #expect(throws: CancellationError.self) {
            _ = try await Task.detached { try provider.analysisCopy("99900002", ceiling: .max, in: folder, gate: ShareIOGate(), shouldContinue: { false }) }.value
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        await #expect(throws: StreamingError.malformedAnswer) {
            _ = try await Task.detached { try provider.analysisCopy("1/2", ceiling: .max, in: folder) }.value
        }
    }

    @Test("An album becomes its streamable songs in order, one at a time with a pause between them")
    func downloadsAnAlbum() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let sleeps = Locked<[TimeInterval]>([])
        let downloader = downloader(rig, sleeps: sleeps)
        defer { downloader.isPaused = true }
        await downloader.enqueue(album: "88800001")
        #expect(downloader.items.map(\.id) == ["track:99900001", "track:99900002", "track:99900003"], "the withdrawn song is left out")
        await settle(downloader)
        let names = downloader.items.compactMap { item -> String? in
            if case .done(let url) = item.state { url.lastPathComponent } else { nil }
        }
        #expect(names == ["1-01 Moonlit Path.flac", "1-02 Fireflies (Quartet Version).flac", "1-03 Dew.flac"])
        #expect(sleeps.withLock { $0 } == [1, 1], "a pause between songs, none before the first")
    }

    @Test("A playlist becomes its songs in order, each once, videos left out")
    func downloadsAPlaylist() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let downloader = downloader(rig)
        defer { downloader.isPaused = true }
        await downloader.enqueue(playlist: "5e6f7a8b-0000-4000-8000-00000000c001")
        #expect(downloader.items.map(\.id) == ["track:99900004", "track:99900001"])
    }

    @Test("When TIDAL asks to wait, the song waits, paused, and is written once the wait ends")
    func waitsWhenAsked() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let server = rig.server
        let sleeps = Locked<[TimeInterval]>([])
        let downloader = TidalDownloader(provider: rig.provider, folder: rig.folder,
                                         sleep: { seconds in
                                             sleeps.withLock { $0.append(seconds) }
                                             server.change { $0.mood = .fine }
                                             try await Task.sleep(for: .seconds(seconds))
                                         }, random: { $0.lowerBound }, gate: ShareIOGate())
        defer { downloader.isPaused = true }
        server.change { $0.mood = .tooMany(retryAfter: 1) }
        downloader.enqueue(songs: ["99900001"])
        await settle(downloader, seconds: 15)
        guard case .done = downloader.items.first?.state else { Issue.record("not written: \(downloader.items)"); return }
        #expect(sleeps.withLock { $0 }.contains { $0 >= 0.5 }, "waited out TIDAL's Retry-After")
    }

    @Test("Paused, nothing is sent; resumed, the queue goes on")
    func pauseHolds() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let downloader = downloader(rig)
        defer { downloader.isPaused = true }
        downloader.isPaused = true
        let before = rig.server.requests.count
        downloader.enqueue(songs: ["99900001"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(downloader.items.map(\.state) == [.queued])
        #expect(rig.server.requests.count == before)
        downloader.isPaused = false
        await settle(downloader)
        guard case .done = downloader.items.first?.state else { Issue.record("not written"); return }
    }

    @Test("Cancelling takes an item off the queue; a song asked for twice is queued once")
    func cancelAndDuplicates() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let downloader = downloader(rig)
        defer { downloader.isPaused = true }
        downloader.isPaused = true
        downloader.enqueue(songs: ["99900001", "99900001", "not-an-id"])
        downloader.enqueue(songs: ["99900002"])
        #expect(downloader.items.map(\.id) == ["track:99900001", "track:99900002"])
        downloader.cancel(item: "track:99900001")
        #expect(downloader.items.map(\.id) == ["track:99900002"])
    }

    @Test("Partial files an earlier run left are removed once stale; fresh ones are spared")
    func stalePartials() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tidal-partials-\(UUID().uuidString)/A/B")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        let stale = folder.appending(path: "old.flac.partial"), fresh = folder.appending(path: "new.flac.partial")
        let kept = folder.appending(path: "song.flac")
        for file in [stale, fresh, kept] { FileManager.default.createFile(atPath: file.path, contents: Data([1])) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: stale.path)
        TidalDownloader.removeStalePartials(in: folder.deletingLastPathComponent().deletingLastPathComponent())
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test("Names are safe: no separators, no leading dot, never empty, at most 120 characters")
    func safeNames() {
        #expect(TidalDownloader.safe("AC/DC: Live") == "AC-DC- Live")
        #expect(TidalDownloader.safe("..hidden") == "hidden")
        #expect(TidalDownloader.safe("  ") == "Unknown")
        #expect(TidalDownloader.safe(String(repeating: "x", count: 200)).count == 120)
    }
}
