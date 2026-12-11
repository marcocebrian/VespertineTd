//
// Vespertine (this fork): TIDAL downloads, only when the listener asks, of a song, an album or a playlist. One song at a time,
// a random pause of 1–3 s between songs; each is opened as playback opens it (`TidalProvider.openStream`: DASH FLAC rewrapped
// into a plain FLAC, frame for frame), written to a `.partial` file, tagged (the ISRC included, so the library's copy links
// make the file and the TIDAL song one song; TIDAL_TRACK_ID too) and renamed. A request to wait pauses the queue until it ends,
// and a playing song's network needs come first.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Observation
import VespertineAudio
import VespertineLibrary
import VespertineStreaming

/// One downloader per downloads folder (the app has one): at start it removes the `.partial` files an earlier run left there.
@MainActor
@Observable
public final class TidalDownloader {
    public enum State: Sendable, Equatable {
        case queued
        /// The fraction of the file written.
        case downloading(Double)
        case done(URL)
        case failed(String)
        /// Waiting for TIDAL's request to wait to end; the reason as the listener reads it.
        case paused(String)
    }

    public struct Item: Sendable, Identifiable, Equatable {
        /// A track to download, or a song, album or playlist whose tracks are still to be read (it is replaced by its tracks
        /// once read, and stays, failed or paused, when it can't be).
        public enum Kind: Sendable, Equatable {
            case track(TidalTrack)
            case song(String)
            case album(String)
            case playlist(String)
        }

        public var kind: Kind
        /// The album, when the track was queued with it (it gives the album artist, so a compilation's tracks share a folder).
        public var album: TidalAlbum?
        public var state: State

        public init(kind: Kind, album: TidalAlbum? = nil, state: State = .queued) {
            self.kind = kind; self.album = album; self.state = state
        }

        /// `track:<id>` (a song not read yet has the same id), `album:<id>` or `playlist:<uuid>`.
        public var id: String {
            switch kind {
            case .track(let track): "track:\(track.id.value)"
            case .song(let id): "track:\(id)"
            case .album(let id): "album:\(id)"
            case .playlist(let uuid): "playlist:\(uuid)"
            }
        }

        public var track: TidalTrack? { if case .track(let track) = kind { track } else { nil } }
        /// The song's artist and album, for its row.
        public var artistLine: String? {
            guard let track else { return nil }
            let parts = [track.artistName, album?.title ?? track.album?.title].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        /// The TIDAL song id, for a track or a song.
        public var songID: String? {
            switch kind {
            case .track(let track): track.id.value
            case .song(let id): id
            default: nil
            }
        }
        /// An album or a playlist, whose tracks are still to be read.
        public var isCollection: Bool {
            switch kind {
            case .album, .playlist: true
            case .track, .song: false
            }
        }
    }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vespertine", isDirectory: true).appendingPathComponent("TIDAL", isDirectory: true)
    }

    public private(set) var items: [Item] = []
    public var folder: URL
    /// The quality the files are asked at (the listener's ceiling, within what the sign-in allows).
    public var ceiling: StreamQuality = .max
    /// Told each file once it is written and in place (the app scans the downloads folder for it).
    @ObservationIgnored public var onDownloaded: ((URL) -> Void)?

    @ObservationIgnored private var provider: TidalProvider?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let random: @Sendable (ClosedRange<Double>) -> Double
    @ObservationIgnored private let gate: ShareIOGate
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// The download being written, to stop it on `cancel`.
    @ObservationIgnored private var running: (id: String, stop: Stop)?
    /// Removing the `.partial` files an earlier run left (a quit or a crash mid-download); downloads start after it.
    @ObservationIgnored let startup: Task<Void, Never>
    /// How long a collection paused by a request to wait waits before it is read again.
    @ObservationIgnored private var collectionWaits: [Item.ID: TimeInterval] = [:]
    /// Collections whose tracks are being read now.
    @ObservationIgnored private var expanding: Set<Item.ID> = []
    /// Bytes asked of the stream per read (smaller in tests, so a small file takes several).
    @ObservationIgnored var readSize = 1 << 20

    /// `sleep` is the pause between songs and the wait through a request to wait; `random` picks the pause in 1...3 s. `gate`
    /// says when a playing song needs the network: downloads hold between reads then.
    public init(provider: TidalProvider?, folder: URL = TidalDownloader.defaultFolder,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                random: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) },
                gate: ShareIOGate = .shared) {
        self.provider = provider
        self.folder = folder
        self.sleep = sleep
        self.random = random
        self.gate = gate
        startup = Task.detached(priority: .utility) { Self.removeStalePartials(in: folder) }
    }

    /// While set nothing downloads (TIDAL switched off or signed out): the song being written stops, leaves no file and goes
    /// back to the queue, and the queue waits. Cleared, the queue goes on where it was.
    public var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { running?.stop.stop() } else { startWorker() }
        }
    }

    /// The account's provider after a sign-in, a change of account or of client (the app keeps one downloader); nil pauses.
    public func use(provider: TidalProvider?) {
        self.provider = provider
        if provider == nil { running?.stop.stop() } else { startWorker() }
    }

    /// Whether anything is waiting, being read or being written.
    public var isBusy: Bool {
        items.contains { item in
            switch item.state {
            case .queued, .downloading, .paused: true
            default: false
            }
        }
    }

    // MARK: Queue

    /// Adds songs by TIDAL id, not already waiting or downloading (a finished or failed one is queued again). Each is read
    /// from TIDAL when its turn comes.
    public func enqueue(songs ids: [String]) {
        insert(ids.filter(TidalID.isNumeric).map { Item(kind: .song($0)) }, replacing: nil)
    }

    /// Adds tracks already read (an album page's), with their album when known.
    public func enqueue(tracks: [TidalTrack], album: TidalAlbum? = nil) {
        insert(tracks.map { Item(kind: .track($0), album: album) }, replacing: nil)
    }

    /// Reads the album (for its artist and title) and its tracks, then queues them. If TIDAL asks to wait, the album waits in
    /// the queue, paused, and is read when the wait ends; any other failure leaves it there, failed, with the reason.
    public func enqueue(album id: String) async {
        await enqueueCollection(Item(kind: .album(id)))
    }

    /// The playlist's tracks, in order; failures as for `enqueue(album:)`.
    public func enqueue(playlist uuid: String) async {
        await enqueueCollection(Item(kind: .playlist(uuid)))
    }

    private func enqueueCollection(_ placeholder: Item) async {
        guard !items.contains(where: { $0.id == placeholder.id }) else { return }
        items.append(placeholder)
        await expand(placeholder.id)
        startWorker()
    }

    /// Takes any item (a song, or an album or playlist not read yet) out of the queue; one being written stops and leaves no
    /// file.
    public func cancel(item id: Item.ID) {
        if let running, running.id == id { running.stop.stop() }
        items.removeAll { $0.id == id }
    }

    /// Takes finished and failed items off the list.
    public func clearFinished() {
        items.removeAll { item in
            switch item.state {
            case .done, .failed: true
            default: false
            }
        }
    }

    /// Puts `new` in the queue (in place of `placeholder` when given), skipping songs already waiting or downloading.
    private func insert(_ new: [Item], replacing placeholder: Item.ID?) {
        var adding: [Item] = []
        for item in new {
            if let index = items.firstIndex(where: { $0.id == item.id && $0.id != placeholder }) {
                switch items[index].state {
                case .done, .failed:
                    items[index].state = .queued
                    if item.track != nil { items[index].kind = item.kind }
                    if item.album != nil { items[index].album = item.album }
                default: break
                }
                continue
            }
            if adding.contains(where: { $0.id == item.id }) { continue }
            adding.append(item)
        }
        if let placeholder, let index = items.firstIndex(where: { $0.id == placeholder }) {
            items.replaceSubrange(index...index, with: adding)
        } else {
            items += adding
        }
        startWorker()
    }

    /// Starts the worker if something can run now. Every change that makes an item runnable calls this, so a worker that found
    /// nothing to do may simply end.
    private func startWorker() {
        if worker == nil, items.contains(where: isRunnable) { worker = Task { await self.run() } }
    }

    /// What the worker may take now: a queued track or song, or a collection a request to wait paused that nobody is reading.
    private func isRunnable(_ item: Item) -> Bool {
        if isPaused || provider == nil { return false }
        return switch (item.kind, item.state) {
        case (.track, .queued), (.song, .queued): true
        case (.album, .paused), (.playlist, .paused): !expanding.contains(item.id)
        default: false
        }
    }

    private func setState(_ id: Item.ID, _ state: State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }

    /// The seconds TIDAL asked to wait, when that is what `error` is.
    nonisolated static func wait(in error: any Error) -> TimeInterval? {
        if case .askedToWait(let seconds) = error as? StreamingError { return max(1, seconds) }
        return nil
    }

    /// Reads a collection's tracks and puts them in its place. A request to wait marks it paused; other failures, failed.
    private func expand(_ id: Item.ID) async {
        guard let item = items.first(where: { $0.id == id }), !expanding.contains(id), let client = provider?.client else { return }
        expanding.insert(id)
        defer { expanding.remove(id); startWorker() }
        do {
            try provider?.running()
            switch item.kind {
            case .album(let albumID):
                // The album's own answer gives the album artist; without it its tracks still download, by track artist.
                let album: TidalAlbum?
                do {
                    try provider?.running()
                    album = try await client.album(albumID, .sync)
                } catch {
                    if Self.wait(in: error) != nil { throw error }
                    album = nil
                }
                try provider?.running()
                let tracks = try await client.albumTracks(albumID, .sync).filter(\.isStreamable)
                insert(tracks.map { Item(kind: .track($0), album: album) }, replacing: id)
            case .playlist(let uuid):
                let tracks = try await client.playlistTracks(uuid, .sync).filter(\.isStreamable)
                insert(tracks.map { Item(kind: .track($0)) }, replacing: id)
            case .track, .song:
                return
            }
        } catch {
            if let seconds = Self.wait(in: error) {
                setState(id, .paused(error.localizedDescription))
                collectionWaits[id] = seconds
            } else {
                setState(id, .failed(error.localizedDescription))
            }
        }
    }

    /// Downloads the queue in order, one song at a time.
    private func run() async {
        await startup.value
        var first = true
        // Every turn of this loop awaits (a download, a pause, a read of a collection), and only items that can run are taken,
        // so it never spins on the main actor.
        while let next = items.first(where: isRunnable) {
            if next.isCollection {
                // A collection a request to wait held up: wait it out, then read it.
                try? await sleep(collectionWaits.removeValue(forKey: next.id) ?? 1)
                await expand(next.id)
                continue
            }
            if !first { try? await sleep(random(1...3)) }
            first = false
            guard let item = items.first(where: { $0.id == next.id && $0.state == .queued }) else { continue }
            await download(item)
        }
        worker = nil
    }

    private func download(_ item: Item) async {
        let id = item.id
        while !isPaused, let provider, items.contains(where: { $0.id == id }) {
            setState(id, .downloading(0))
            let stop = Stop()
            running = (id, stop)
            defer { running = nil }
            do {
                // A song queued by id is read now: its title, numbers, ISRC and album for the name and the tags.
                var current = items.first { $0.id == id } ?? item
                // Before each request: a provider stopped (TIDAL switched off) has let go of its connection.
                try provider.running()
                if current.track == nil, let songID = current.songID {
                    let track = try await provider.client.track(songID, .sync)
                    current.kind = .track(track)
                    if let index = items.firstIndex(where: { $0.id == id }) { items[index].kind = current.kind }
                }
                guard let track = current.track else { return }
                try provider.running()
                if current.album == nil, let albumID = track.album?.id?.value {
                    current.album = try? await provider.client.album(albumID, .sync)
                    if let index = items.firstIndex(where: { $0.id == id }) { items[index].album = current.album }
                }
                try provider.running()
                let cover: Data? = if let uuid = track.album?.cover ?? current.album?.cover {
                    try? await provider.client.image(uuid, size: 1280, .sync)
                } else { nil }
                let edit = Self.tags(for: track, album: current.album, cover: cover)
                let progress: @Sendable (Double) -> Void = { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, let index = self.items.firstIndex(where: { $0.id == id }),
                              case .downloading = self.items[index].state else { return }
                        self.items[index].state = .downloading(fraction)
                    }
                }
                let (folder, ceiling, gate, readSize, album) = (folder, ceiling, gate, readSize, current.album)
                // On a thread of its own, never one of the cooperative pool: opening the stream and the copy block for the
                // whole download.
                let url = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                    let thread = Thread {
                        continuation.resume(with: Result {
                            try Self.yieldToPlayback(gate, stop: stop)
                            let reader = try provider.openStream(track.id.value, ceiling: ceiling)
                            let destination = Self.destination(for: track, album: album, in: folder, fileExtension: reader.fileExtension)
                            return try Self.write(reader, gate: gate, readSize: readSize, to: destination, tags: edit, stop: stop,
                                                  progress: progress)
                        })
                    }
                    thread.name = "Vespertine TIDAL Download"
                    thread.qualityOfService = .utility
                    thread.start()
                }
                setState(id, .done(url))
                onDownloaded?(url)
                return
            } catch {
                if stop.stopped { setState(id, .queued); return }   // paused (a cancelled item is gone already)
                // TIDAL switched off or signed out under it: the song waits for the next provider instead of failing.
                if let streaming = error as? StreamingError, streaming == .off || streaming == .signedOut {
                    setState(id, .queued)
                    if self.provider === provider { self.provider = nil }
                    return
                }
                if let seconds = Self.wait(in: error) {
                    setState(id, .paused(error.localizedDescription))
                    try? await sleep(seconds)
                    continue
                }
                setState(id, .failed(error.localizedDescription))
                return
            }
        }
        // Paused (or signed out) while it waited: it waits in the queue again.
        if let index = items.firstIndex(where: { $0.id == id }), case .paused = items[index].state { items[index].state = .queued }
        if let index = items.firstIndex(where: { $0.id == id }), case .downloading = items[index].state { items[index].state = .queued }
    }

    /// Deletes the `.partial` files under `folder` that an earlier run left: those not written to for `age` (an hour). One
    /// downloader per folder: another instance's partial file is only spared while it is fresh.
    nonisolated static func removeStalePartials(in folder: URL, olderThan age: TimeInterval = 3600, now: Date = Date()) {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for case let file as URL in files where file.pathExtension == "partial" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) >= age { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Writing (off the main actor)

    /// Stops a download being written (its reader's requests end at once).
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var reader: (any RemoteCacheReader)?
        private var done = false
        var stopped: Bool { lock.withLock { done } }
        func attach(_ reader: any RemoteCacheReader) {
            let stopNow = lock.withLock { () -> Bool in self.reader = reader; return done }
            if stopNow { reader.cancel() }
        }
        func stop() {
            let current = lock.withLock { () -> (any RemoteCacheReader)? in done = true; return reader }
            current?.cancel()
        }
    }

    /// Reads `reader` from start to end into `<destination>.partial`, tags it, and renames it to `destination` (replacing an
    /// earlier download of the same song in one step). The partial file is removed when anything fails.
    nonisolated static func write(_ reader: any RemoteCacheReader, gate: ShareIOGate, readSize: Int = 1 << 20, to destination: URL,
                                  tags: TagEdit, stop: Stop, progress: @Sendable (Double) -> Void) throws -> URL {
        stop.attach(reader)
        defer { reader.cancel() }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("partial")
        try? fileManager.removeItem(at: partial)
        guard fileManager.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            var offset: Int64 = 0
            while offset < reader.size {
                try yieldToPlayback(gate, stop: stop)
                let part = try reader.read(at: offset, count: Int(min(Int64(readSize), reader.size - offset)))
                guard !part.isEmpty else { throw StreamingError.malformedAnswer }
                try handle.write(contentsOf: part)
                offset += Int64(part.count)
                progress(Double(offset) / Double(max(1, reader.size)))
            }
            try handle.synchronize()
            try handle.close()
            try TagWriter.writeNewFileTags(tags, at: partial)
            if stop.stopped { throw CancellationError() }
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: partial)
            } else {
                try fileManager.moveItem(at: partial, to: destination)
            }
            return destination
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
    }

    /// Holds while a playing song needs the network, as the share cache's copies do; throws once the download is stopped.
    nonisolated static func yieldToPlayback(_ gate: ShareIOGate, stop: Stop) throws {
        while true {
            if stop.stopped { throw CancellationError() }
            guard gate.isPaused else { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // MARK: Names and tags

    /// `<folder>/<Album Artist>/<Album>/<disc>-<track, 2 digits> <Title>.<ext>`.
    nonisolated static func destination(for track: TidalTrack, album: TidalAlbum?, in folder: URL, fileExtension: String) -> URL {
        let artist = album?.artistName ?? track.artistName ?? "Unknown Artist"
        let albumTitle = album?.title ?? track.album?.title ?? "Unknown Album"
        let name = String(format: "%d-%02d ", track.volumeNumber ?? 1, track.trackNumber ?? 0) + safe(displayTitle(track))
        return folder.appendingPathComponent(safe(artist), isDirectory: true).appendingPathComponent(safe(albumTitle), isDirectory: true)
            .appendingPathComponent(name).appendingPathExtension(fileExtension)
    }

    public nonisolated static func displayTitle(_ track: TidalTrack) -> String {
        let title = track.title ?? track.id.value
        guard let version = track.version, !version.isEmpty, !title.contains(version) else { return title }
        return "\(title) (\(version))"
    }

    /// A file or folder name: no path separators or colons, no leading dot (hidden), not empty, at most 120 characters.
    nonisolated static func safe(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 120 { cleaned = String(cleaned.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return cleaned.isEmpty ? "Unknown" : cleaned
    }

    /// Title, artist, album, album artist, track and disc, date, ISRC, copyright, ReplayGain, cover and TIDAL_TRACK_ID.
    nonisolated static func tags(for track: TidalTrack, album: TidalAlbum?, cover: Data?) -> TagEdit {
        var fields: [TagField: String?] = [
            .title: displayTitle(track),
            .artist: track.artistName,
            .album: album?.title ?? track.album?.title,
            .albumArtist: album?.artistName ?? track.artistName,
            .trackNumber: track.trackNumber.map(String.init),
            .discNumber: track.volumeNumber.map(String.init),
            .isrc: track.isrc,
        ]
        if let date = album?.releaseDate, !date.isEmpty { fields[.releaseDate] = date }
        if let total = album?.numberOfVolumes { fields[.discTotal] = String(total) }
        if let total = album?.numberOfTracks, album?.numberOfVolumes ?? 1 == 1 { fields[.trackTotal] = String(total) }
        var custom: [String: String?] = ["TIDAL_TRACK_ID": track.id.value]
        if let copyright = track.copyright ?? album?.copyright { custom["COPYRIGHT"] = copyright }
        if let gain = track.replayGain { custom["REPLAYGAIN_TRACK_GAIN"] = String(format: "%.2f dB", gain) }
        if let peak = track.peak { custom["REPLAYGAIN_TRACK_PEAK"] = String(format: "%.6f", peak) }
        return TagEdit(fields: fields.filter { $0.value != nil }, custom: custom, artwork: cover.map { .replace($0) })
    }
}
