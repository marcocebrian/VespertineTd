//
// Vespertine: TIDAL (unofficial, beta). A TIDAL song as bytes for the transient playback cache, read like a file by ranges.
// One file at one address ("BTS") is read as it is. MPEG-DASH is read segment by segment: hi-res FLAC is rewrapped into a
// plain FLAC file (the frames untouched, with a seek table so a seek lands on its segment at once), and the Dolby formats are
// passed on as the fragmented MP4 they are, for the system's player. The file's size must be known before the first byte is
// copied, so a DASH song's segments are measured when it opens, from each one's first bytes. Addresses TIDAL signed for a
// while are asked for again when they expire mid-song, for exactly the same tier, so the song keeps its format; a stream that
// comes back different stops the song instead of joining two files.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineStreaming

/// How a reader asks TIDAL again for a song's addresses, when the ones it has expired. Blocks.
typealias TidalReresolve = @Sendable () throws -> TidalStream

enum TidalReader {
    /// What a stream opens as.
    static func open(_ stream: TidalStream, cdn: TidalCDN, policy: StreamAddressPolicy, reresolve: @escaping TidalReresolve) throws -> any RemoteCacheReader {
        switch stream.delivery {
        case .file:
            return try TidalFileReader(stream, policy: policy, reresolve: reresolve)
        case .dash:
            return try TidalDASHReader(stream, cdn: cdn, reresolve: reresolve)
        }
    }

    static func streamingError(_ failure: TidalFetchFailure) -> any Error {
        switch failure {
        case .expired: StreamingError.status(403)
        case .status(let code): StreamingError.status(code)
        case .cancelled: CancellationError()
        case .network(let reason): StreamingError.notAnswering(reason)
        case .short: StreamingError.notAnswering(String(localized: "The connection was lost.", comment: "A streamed song's bytes stopped short of what the server said it would send."))
        }
    }
}

/// TIDAL sent a different stream for a song mid-way (its length or format moved): the song stops rather than joining two.
struct TidalStreamChanged: Error, LocalizedError, Equatable {
    var errorDescription: String? {
        String(localized: "TIDAL sent a different stream partway through the song. Play it again.", comment: "A TIDAL song's stream changed while it was playing, so it was stopped.")
    }
}

// MARK: One file at one address

/// A BTS song: one file at one signed address, read by ranges with the playback cache's own reader. When the address
/// expires, TIDAL is asked again for the same tier and the read goes on from the new address, if it is the same file.
final class TidalFileReader: RemoteCacheReader, DeliveredStream, @unchecked Sendable {
    let delivery: StreamDelivery
    let size: Int64
    let fileExtension: String
    let tier: TidalTier
    var notAnsweringMessage: String? { StreamingCore.notAnsweringMessage }
    var silenceLimit: TimeInterval? { StreamingCore.silenceLimit }
    var quietFor: TimeInterval? { lock.withLock { inner }.quietFor }
    var changedSinceOpen: Bool { lock.withLock { changed } }

    private let lock = NSLock()
    private var inner: HTTPStreamReader
    private var changed = false
    private var cancelled = false
    private let policy: StreamAddressPolicy
    private let reresolve: TidalReresolve
    /// How many times an expired address was replaced: a server that expires every address at once is not asked for ever.
    private var renewals = 0
    static let maximumRenewals = 8

    init(_ stream: TidalStream, policy: StreamAddressPolicy, reresolve: @escaping TidalReresolve) throws {
        guard case .file(let url) = stream.delivery else { throw StreamingError.malformedAnswer }
        self.policy = policy
        self.reresolve = reresolve
        delivery = stream.delivered
        tier = stream.tier
        inner = try Self.reader(url, policy: policy, fallback: stream.fileExtension)
        size = inner.size
        // The bytes say what they are; TIDAL's word stands when they don't.
        fileExtension = inner.fileExtension.isEmpty ? stream.fileExtension : inner.fileExtension
    }

    private static func reader(_ url: URL, policy: StreamAddressPolicy, fallback: String) throws -> HTTPStreamReader {
        do {
            return try HTTPStreamReader(url: url, options: .init(policy: policy, idleTimeout: StreamingCore.silenceLimit,
                                                                 notAnsweringMessage: StreamingCore.notAnsweringMessage,
                                                                 silenceLimit: StreamingCore.silenceLimit, fallbackExtension: fallback))
        } catch StreamRefusal.status(let code) where [401, 403, 410].contains(code) {
            throw TidalFetchFailure.expired
        }
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        var renewed = false
        while true {
            let reader = try lock.withLock { () throws -> HTTPStreamReader in
                if cancelled { throw CancellationError() }
                return inner
            }
            do {
                return try reader.read(at: offset, count: count)
            } catch StreamRefusal.status(let code) where [401, 403, 410].contains(code) && !renewed {
                renewed = true
                try renew(replacing: reader)
            }
        }
    }

    /// Asks TIDAL for the song again and reads on from the new address, unless another read already did.
    private func renew(replacing old: HTTPStreamReader) throws {
        guard lock.withLock({ inner === old && renewals < Self.maximumRenewals }) else {
            if lock.withLock({ inner === old }) { throw StreamingError.status(403) }
            return
        }
        let stream = try reresolve()
        guard case .file(let url) = stream.delivery, stream.tier == tier else { return try differs() }
        let fresh: HTTPStreamReader
        do {
            fresh = try Self.reader(url, policy: policy, fallback: stream.fileExtension)
        } catch TidalFetchFailure.expired {
            throw StreamingError.status(403)
        }
        guard fresh.size == size else { return try differs() }
        try lock.withLock {
            if cancelled { fresh.cancel(); throw CancellationError() }
            renewals += 1
            if inner === old { inner = fresh }
        }
    }

    private func differs() throws {
        lock.withLock { changed = true }
        throw TidalStreamChanged()
    }

    func cancel() {
        let reader = lock.withLock { () -> HTTPStreamReader in
            cancelled = true
            return inner
        }
        reader.cancel()
    }
}

// MARK: MPEG-DASH

/// A DASH song, read segment by segment. FLAC is rewrapped into a plain FLAC file; anything else (the Dolby formats) is the
/// initialization segment and the media segments back to back, a fragmented MP4 the system's player reads.
final class TidalDASHReader: RemoteCacheReader, DeliveredStream, @unchecked Sendable {
    let delivery: StreamDelivery
    let size: Int64
    let fileExtension: String
    let tier: TidalTier
    /// FLAC rewrapped frame for frame (false: the segments are passed on as they are).
    let rewraps: Bool
    var notAnsweringMessage: String? { StreamingCore.notAnsweringMessage }
    var silenceLimit: TimeInterval? { StreamingCore.silenceLimit }
    var quietFor: TimeInterval? { cdn.quietFor }
    var changedSinceOpen: Bool { lock.withLock { changed } }

    /// How much of a segment is asked for to measure it: its 'moof' and more. A FLAC segment's moof is a few hundred bytes.
    static let measureBytes = 16 << 10
    /// Segments kept in memory once read: the one playing, the next, and a seek's.
    static let keptSegments = 6

    private let cdn: TidalCDN
    private let reresolve: TidalReresolve
    private let track: DASHFLACTrack?
    /// The file's first bytes: the FLAC header with its seek table, or the initialization segment.
    private let header: Data
    /// Where each segment's bytes begin in the file, and how many there are.
    private let starts: [Int64]
    private let lengths: [Int]
    private let codec: String

    private let lock = NSCondition()
    private var urls: [URL]
    private var kept: [Int: Data] = [:]
    private var order: [Int] = []
    private var inFlight: Set<Int> = []
    private var changed = false
    private var renewals = 0
    private var lastRenewal: TimeInterval = -.infinity

    init(_ stream: TidalStream, cdn: TidalCDN, reresolve: @escaping TidalReresolve) throws {
        guard case .dash(let manifest) = stream.delivery, !manifest.segments.isEmpty else { throw StreamingError.malformedAnswer }
        self.cdn = cdn
        self.reresolve = reresolve
        delivery = stream.delivered
        tier = stream.tier
        codec = stream.codec
        rewraps = stream.isFLAC
        fileExtension = stream.fileExtension
        urls = manifest.segments.map(\.url)

        // The first segment is read whole (it plays first); the others are measured from their first bytes.
        var first: Data?
        let initData: Data
        do {
            initData = try Self.fetch(cdn, manifest.initialization, range: nil)
        } catch let failure as TidalFetchFailure {
            throw TidalReader.streamingError(failure)
        }
        var lengths = Array(repeating: 0, count: manifest.segments.count)
        if stream.isFLAC {
            let total = Self.samples(manifest)
            let track: DASHFLACTrack
            do {
                track = try DASHFLAC.track(initSegment: initData, totalSamples: total)
            } catch MP4Refusal.protected {
                throw StreamingError.protectedStream(service: Tidal.name)
            } catch {
                throw StreamingError.malformedAnswer
            }
            self.track = track
            var durations = Array(repeating: Int64(0), count: manifest.segments.count)
            var firsts = Array(repeating: Int64(0), count: manifest.segments.count)
            let measured = try Self.measureAll(cdn, manifest.segments.map(\.url), track: track)
            for (index, value) in measured.enumerated() {
                lengths[index] = value.bytes
                durations[index] = value.duration
                firsts[index] = value.firstDuration
                if index == 0 { first = value.frames }
            }
            // The seek table counts in samples and from the first frame.
            var points: [(sample: UInt64, offset: UInt64, frameSamples: UInt16)] = []
            var sample: Int64 = 0
            var offset: Int64 = 0
            let rate = Int64(track.streamInfo.sampleRate)
            for index in lengths.indices {
                let inSamples = Int64(track.timescale) == rate ? sample : sample * rate / Int64(track.timescale)
                let frameSamples = Int64(track.timescale) == rate ? firsts[index] : firsts[index] * rate / Int64(track.timescale)
                if points.last.map({ UInt64(inSamples) > $0.sample }) ?? true {
                    points.append((UInt64(inSamples), UInt64(offset), UInt16(clamping: frameSamples)))
                }
                sample += durations[index]
                offset += Int64(lengths[index])
            }
            header = DASHFLAC.header(track, points: points)
        } else {
            track = nil
            header = initData
            let sizes = try Self.lengthsAll(cdn, manifest.segments.map(\.url))
            for (index, value) in sizes.enumerated() {
                lengths[index] = value.length
                if index == 0 { first = value.data }
            }
        }
        var starts: [Int64] = []
        var at = Int64(header.count)
        for length in lengths {
            starts.append(at)
            at += Int64(length)
        }
        self.starts = starts
        self.lengths = lengths
        size = at
        if let first {
            kept[0] = first
            order = [0]
        }
    }

    // MARK: Opening

    /// The song's length in samples from the manifest's, which counts in its own timescale.
    static func samples(_ manifest: DASHManifest) -> Int64? {
        let duration = manifest.totalDuration
        guard duration > 0, manifest.timescale > 0 else { return nil }
        guard let rate = manifest.sampleRate.map(Int64.init), rate > 0, rate != manifest.timescale else { return duration }
        let (product, overflow) = duration.multipliedReportingOverflow(by: rate)
        return overflow ? nil : product / manifest.timescale
    }

    private static func fetch(_ cdn: TidalCDN, _ url: URL, range: ClosedRange<Int>?) throws -> Data {
        try cdn.get(url, range: range).data
    }

    struct Measured: Sendable {
        var bytes: Int
        var duration: Int64
        var firstDuration: Int64
        /// The segment's frames, when it was read whole.
        var frames: Data?
    }

    /// Every segment's frame length, the first read whole and the rest from their first bytes, several at once.
    private static func measureAll(_ cdn: TidalCDN, _ urls: [URL], track: DASHFLACTrack) throws -> [Measured] {
        try concurrently(urls.count) { index in
            if index == 0 {
                let whole = try fetch(cdn, urls[0], range: nil)
                let segment = try DASHFLAC.segment(whole, track: track)
                guard let measured = try DASHFLAC.measure(prefix: whole, length: whole.count, track: track) else { throw MP4Refusal.malformed("segment") }
                return Measured(bytes: segment.frames.count, duration: segment.duration, firstDuration: measured.firstDuration, frames: segment.frames)
            }
            let part = try cdn.get(urls[index], range: 0...(measureBytes - 1))
            guard let total = part.total else { throw TidalFetchFailure.short }
            if part.data.count < total, let measured = try DASHFLAC.measure(prefix: part.data, length: total, track: track) {
                return Measured(bytes: measured.bytes, duration: measured.duration, firstDuration: measured.firstDuration)
            }
            // A short segment arrived whole, or its boxes reach past the part: read it all.
            let whole = part.data.count == total ? part.data : try fetch(cdn, urls[index], range: nil)
            let segment = try DASHFLAC.segment(whole, track: track)
            guard let measured = try DASHFLAC.measure(prefix: whole, length: whole.count, track: track) else { throw MP4Refusal.malformed("segment") }
            return Measured(bytes: segment.frames.count, duration: segment.duration, firstDuration: measured.firstDuration)
        }
    }

    /// Every segment's length as it is, the first read whole.
    private static func lengthsAll(_ cdn: TidalCDN, _ urls: [URL]) throws -> [(length: Int, data: Data?)] {
        try concurrently(urls.count) { index in
            if index == 0 {
                let data = try fetch(cdn, urls[0], range: nil)
                return (data.count, data)
            }
            let part = try cdn.get(urls[index], range: 0...0)
            guard let total = part.total, total > 0 else { throw TidalFetchFailure.short }
            return (total, nil)
        }
    }

    /// Runs `work` for 0..<count on up to six threads, in order of index; the first failure is thrown.
    private static func concurrently<T: Sendable>(_ count: Int, _ work: @escaping @Sendable (Int) throws -> T) throws -> [T] {
        let results = Locked([Int: Result<T, any Error>]())
        let next = Locked(0)
        let group = DispatchGroup()
        for _ in 0..<min(6, count) {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                while true {
                    let index = next.withLock { value -> Int in
                        defer { value += 1 }
                        return value
                    }
                    guard index < count else { return }
                    if results.withLock({ $0.values.contains { if case .failure = $0 { true } else { false } } }) { return }
                    let result = Result { try work(index) }
                    results.withLock { $0[index] = result }
                }
            }
        }
        group.wait()
        let all = results.withLock { $0 }
        var out: [T] = []
        for index in 0..<count {
            switch all[index] {
            case .success(let value): out.append(value)
            case .failure(let error):
                if let failure = error as? TidalFetchFailure { throw TidalReader.streamingError(failure) }
                if error is MP4Refusal { throw StreamingError.malformedAnswer }
                throw error
            case nil:
                // A failure elsewhere stopped the walk before this one.
                for value in all.values { if case .failure(let error) = value { throw error } }
                throw StreamingError.malformedAnswer
            }
        }
        return out
    }

    // MARK: Reading

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let end = min(size, offset + Int64(count))
        var out = Data(capacity: Int(end - offset))
        var position = offset
        var last = -1
        while position < end {
            if position < Int64(header.count) {
                let stop = min(end, Int64(header.count))
                out.append(header.subdata(in: Int(position)..<Int(stop)))
                position = stop
                continue
            }
            let index = segment(at: position)
            let bytes = try segmentBytes(index)
            let within = Int(position - starts[index])
            let stop = min(Int(end - starts[index]), bytes.count)
            out.append(bytes.subdata(in: within..<stop))
            position = starts[index] + Int64(stop)
            last = index
        }
        if last >= 0, last + 1 < lengths.count { prefetch(last + 1) }
        return out
    }

    /// The segment byte `offset` of the file is in (past the header).
    private func segment(at offset: Int64) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private func prefetch(_ index: Int) {
        let wanted = lock.withLock { kept[index] == nil && !inFlight.contains(index) && !changed }
        guard wanted, !cdn.isCancelled else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in _ = try? self?.segmentBytes(index) }
    }

    /// Segment `index`'s bytes in the file: read once, kept a while, shared by every read that wants them meanwhile.
    func segmentBytes(_ index: Int) throws -> Data {
        lock.lock()
        while true {
            if cdn.isCancelled { lock.unlock(); throw CancellationError() }
            if changed { lock.unlock(); throw TidalStreamChanged() }
            if let bytes = kept[index] {
                order.removeAll { $0 == index }
                order.append(index)
                lock.unlock()
                return bytes
            }
            if !inFlight.contains(index) { break }
            _ = lock.wait(until: Date().addingTimeInterval(0.05))
        }
        inFlight.insert(index)
        lock.unlock()
        let result = Result { try load(index) }
        lock.lock()
        inFlight.remove(index)
        if case .success(let bytes) = result {
            kept[index] = bytes
            order.removeAll { $0 == index }
            order.append(index)
            while order.count > Self.keptSegments { kept[order.removeFirst()] = nil }
        }
        lock.broadcast()
        lock.unlock()
        return try result.get()
    }

    /// Fetches segment `index` and turns it into the file's bytes, asking TIDAL for fresh addresses once if they expired.
    private func load(_ index: Int) throws -> Data {
        var renewed = false
        while true {
            let url = lock.withLock { urls[index] }
            let data: Data
            do {
                data = try cdn.get(url).data
            } catch TidalFetchFailure.expired where !renewed {
                renewed = true
                try renew(after: url, index: index)
                continue
            } catch let failure as TidalFetchFailure {
                throw TidalReader.streamingError(failure)
            }
            let bytes: Data
            if let track {
                do {
                    bytes = try DASHFLAC.segment(data, track: track).frames
                } catch {
                    throw StreamingError.malformedAnswer
                }
            } else {
                bytes = data
            }
            // Not the length measured when the song opened: a different file now sits at the address.
            guard bytes.count == lengths[index] else { return try differs() }
            return bytes
        }
    }

    /// Asks TIDAL for the song again at the same tier, unless another read just did, and takes the new addresses if the
    /// manifest describes the same stream.
    private func renew(after url: URL, index: Int) throws {
        let current = lock.withLock { urls[index] }
        if current != url { return }
        guard lock.withLock({ renewals < TidalFileReader.maximumRenewals }) else { throw StreamingError.status(403) }
        let stream = try reresolve()
        guard case .dash(let manifest) = stream.delivery, stream.tier == tier, stream.codec == codec,
              manifest.segments.count == lengths.count else { _ = try differs(); return }
        lock.withLock {
            renewals += 1
            if urls[index] == url {
                urls = manifest.segments.map(\.url)
            }
        }
    }

    private func differs() throws -> Data {
        lock.withLock {
            changed = true
            lock.broadcast()
        }
        throw TidalStreamChanged()
    }

    func cancel() {
        cdn.cancel()
        lock.withLock { lock.broadcast() }
    }
}
