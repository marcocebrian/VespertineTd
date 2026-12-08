//
// Vespertine: a TIDAL song read for the playback cache, against the fake TIDAL. DASH FLAC rewrapped with a seek table and
// measured before the first byte (its size known at open), read by ranges in any order and at once from several threads;
// the Dolby formats passed on as they are; one file (BTS) read by ranges; addresses that expire mid-song asked for again at
// the same tier; a stream that comes back different stopping the song; and a cancelled copy giving up at once.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL readers")
struct TidalReaderTests {
    struct Rig {
        let server: FakeTidal
        let resolver: TidalStreamResolver
        let cdn: TidalCDN
    }

    private func rig() async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let store = MemoryCredentialStore()
        let pair = server.issue()
        let credential = TidalCredential(method: .page, clientID: FakeTidal.pkceClient.id, userID: FakeTidal.userID, countryCode: "NL",
                                         accessToken: pair.access, refreshToken: pair.refresh, expiresAt: Date().addingTimeInterval(3600))
        try store.save(try JSONEncoder().encode(credential), provider: Tidal.providerID, account: "acct")
        let http = TidalHTTP(session: TidalHTTP.makeSession(timeout: 20), gate: RequestGate())
        let auth = TidalAuth(account: "acct", store: store, client: FakeTidal.credentials, endpoints: server.endpoints, http: http, pause: { _ in })
        let client = TidalClient(auth: auth, http: http, endpoints: server.endpoints)
        return Rig(server: server, resolver: TidalStreamResolver(client: client, allowsLoopbackHTTP: true),
                   cdn: TidalCDN(timeout: 20, allowsLoopbackHTTP: true))
    }

    /// Opens a song the way the provider does, off the test's own task (opening blocks).
    private func open(_ rig: Rig, _ id: String, ceiling: StreamQuality = .max) async throws -> any RemoteCacheReader {
        let stream = try await rig.resolver.resolve(id, ceiling: ceiling)
        let resolver = rig.resolver
        let cdn = rig.cdn
        return try await Task.detached {
            try TidalReader.open(stream, cdn: cdn, policy: .listenersOwn) {
                try TidalBlocking.wait { try await resolver.resolve(id, exactly: stream.tier) }
            }
        }.value
    }

    private func readAll(_ reader: any RemoteCacheReader, chunk: Int = 4096, from start: Int64 = 0) async throws -> Data {
        try await Task.detached {
            var out = Data()
            var offset: Int64 = start
            while offset < reader.size {
                let part = try reader.read(at: offset, count: chunk)
                #expect(!part.isEmpty)
                out.append(part)
                offset += Int64(part.count)
            }
            return out
        }.value
    }

    /// The file with its SEEKTABLE block taken out, and the seek points it held.
    static func withoutSeekTable(_ flac: Data) throws -> (file: Data, points: [(sample: UInt64, offset: UInt64, frameSamples: UInt16)]) {
        let bytes = [UInt8](flac)
        #expect(bytes.starts(with: Array("fLaC".utf8)))
        #expect(bytes[4] & 0x7f == 0, "STREAMINFO first")
        #expect(bytes[4] & 0x80 == 0, "STREAMINFO is not the last block: a seek table follows")
        let seek = 8 + FLACStreamInfo.length
        #expect(bytes[seek] == 0x83, "the SEEKTABLE, marked last")
        let length = Int(bytes[seek + 1]) << 16 | Int(bytes[seek + 2]) << 8 | Int(bytes[seek + 3])
        #expect(length % 18 == 0)
        var points: [(UInt64, UInt64, UInt16)] = []
        func value(_ at: Int, _ count: Int) -> UInt64 { bytes[at..<at + count].reduce(0) { $0 << 8 | UInt64($1) } }
        for at in stride(from: seek + 4, to: seek + 4 + length, by: 18) {
            points.append((value(at, 8), value(at + 8, 8), UInt16(value(at + 16, 2))))
        }
        var file = Data(bytes[0..<seek])
        file[4] = 0x80
        file.append(contentsOf: bytes[(seek + 4 + length)...])
        return (file, points)
    }

    static func rewrapped(_ name: String) throws -> Data {
        let set = try DASHFLACTests.set(name)
        return try DASHFLAC.rewrap(initSegment: set.initSegment, segments: set.segments)
    }

    // MARK: DASH FLAC

    @Test("A hi-res song is rewrapped into the source's FLAC file plus a seek table, its size known before the first byte")
    func dashRewrapped() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let set = try DASHFLACTests.set("hires")
        let reader = try await open(rig, "99900002")
        let dash = try #require(reader as? TidalDASHReader)
        #expect(dash.rewraps && dash.fileExtension == "flac" && dash.tier == .hiResLossless)
        // Measured from their first bytes: segments 2 and 3 were asked for by range, the first whole.
        let ranged = rig.server.requests.filter { $0.path.hasPrefix("/media/99900002/") && $0.range != nil }.map { ($0.path as NSString).lastPathComponent }
        #expect(Set(ranged) == ["2.mp4", "3.mp4"])
        let file = try await readAll(reader)
        #expect(Int64(file.count) == reader.size)
        let (plain, points) = try Self.withoutSeekTable(file)
        let rewrapped = try DASHFLAC.rewrap(initSegment: set.initSegment, segments: set.segments)
        #expect(plain == rewrapped, "with its seek table taken out, the file is the rewrapped source, byte for byte")
        #expect(file.suffix(from: try DASHFLACTests.audioStart(file)) == set.source.suffix(from: try DASHFLACTests.audioStart(set.source)), "the source's frames")
        // One point per segment, each at its first frame.
        #expect(points.count == 3)
        let header = try DASHFLACTests.audioStart(file)
        let frames = [UInt8](file)
        let info = try DASHFLAC.track(initSegment: set.initSegment).streamInfo
        for point in points {
            let number = DASHFLACTests.frameNumber(frames, at: header + Int(point.offset))
            #expect(UInt64(number) * UInt64(info.maximumBlockSize) == point.sample)
            #expect(point.frameSamples == info.maximumBlockSize)
        }
        #expect(points.map(\.sample) == [0, 40960, 81920])
        // The engine's decoder reads it as the source's samples.
        let ours = try DASHFLACTests.decoded(file)
        let source = try DASHFLACTests.decoded(set.source)
        #expect(ours.frames == source.frames && SHA256.hash(data: ours.pcm) == SHA256.hash(data: source.pcm))
    }

    @Test("Reads in any order, from several threads at once, give the same bytes, and each segment is fetched once")
    func dashConcurrent() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let reader = try await open(rig, "99900002")
        let whole = try await readAll(reader, chunk: 1 << 20)
        let size = Int(reader.size)
        let pieces = stride(from: 0, to: size, by: 3001).map { $0 }.shuffled()
        let results = Locked([Int: Data]())
        await withTaskGroup(of: Void.self) { group in
            for start in pieces {
                group.addTask {
                    let data = try? await Task.detached { try reader.read(at: Int64(start), count: 3001) }.value
                    results.withLock { $0[start] = data }
                }
            }
        }
        for start in pieces {
            #expect(results.withLock { $0[start] } == whole.subdata(in: start..<min(size, start + 3001)))
        }
        let whole3 = rig.server.requests.filter { $0.path == "/media/99900002/3.mp4" && $0.range == nil }
        #expect(whole3.count == 1, "segment 3 read whole once, however many reads wanted it")
        #expect(try reader.read(at: reader.size, count: 10).isEmpty)
    }

    @Test("A media server that ignores ranges still gives the same file")
    func dashNoRanges() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.ignoresRanges = true }
        let reader = try await open(rig, "99900002")
        let (plain, _) = try Self.withoutSeekTable(try await readAll(reader))
        #expect(plain == (try Self.rewrapped("hires")))
    }

    @Test("Addresses that expire mid-song are asked for again at the same tier, once, and the song reads on")
    func dashExpiry() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let reader = try await open(rig, "99900002")
        let asked = rig.server.requests("/v1/tracks/99900002/playbackinfopostpaywall").count
        rig.server.change { $0.mediaVersion = 2 }
        let (plain, _) = try Self.withoutSeekTable(try await readAll(reader))
        #expect(plain == (try Self.rewrapped("hires")))
        let again = rig.server.requests("/v1/tracks/99900002/playbackinfopostpaywall")
        #expect(again.count == asked + 1, "one fresh answer for every segment that had expired")
        #expect(again.last?.query["audioquality"] == "HI_RES_LOSSLESS")
        #expect(rig.server.requests.contains { $0.path == "/media/99900002/3.mp4" && $0.query["v"] == "2" })
    }

    @Test("A stream that comes back different mid-song stops the song instead of joining two files")
    func dashChanged() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let reader = try await open(rig, "99900002")
        // The same addresses now hold another recording (the CD set's segments are other lengths).
        rig.server.change { $0.mediaSet["99900002"] = "cd" }
        await #expect(throws: TidalStreamChanged.self) {
            try await Task.detached { _ = try reader.read(at: reader.size - 10, count: 10) }.value
        }
        #expect(reader.changedSinceOpen)
    }

    @Test("A cancelled copy gives up at once, and later reads fail")
    func dashCancelled() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let reader = try await open(rig, "99900002")
        reader.cancel()
        await #expect(throws: (any Error).self) {
            try await Task.detached { _ = try reader.read(at: reader.size - 10, count: 10) }.value
        }
        #expect(reader.quietFor == 0)
        #expect(reader.silenceLimit == StreamingCore.silenceLimit)
    }

    @Test("A protected init segment is refused in words, and a Dolby stream is passed on as the fragmented MP4 it is")
    func dashPassthroughAndProtected() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let set = try DASHFLACTests.set("hires")
        // The Dolby case: the same segments named ec-3 are passed on whole, init segment first.
        rig.server.change {
            $0.atmos.insert("99900002")
            $0.manifests["99900002"] = rig.server.defaultManifest("99900002", codecs: "ec-3")
        }
        let reader = try await open(rig, "99900002")
        #expect(reader.fileExtension == "m4a")
        #expect((reader as? TidalDASHReader)?.rewraps == false)
        let file = try await readAll(reader, chunk: 10_000)
        #expect(file == set.initSegment + set.segments.reduce(Data(), +))

        // An init segment whose sample entry is encrypted ('enca'), though the manifest said nothing.
        let stream = try await rig.resolver.resolve("99900002", ceiling: .max)
        var changed = stream
        changed.codec = "flac"
        let flac = changed
        rig.server.change { $0.mediaSet["99900002"] = "enca" }
        let cdn = rig.cdn
        await #expect(throws: (any Error).self) {
            try await Task.detached { _ = try TidalReader.open(flac, cdn: cdn, policy: .listenersOwn) { stream } }.value
        }
    }

    // MARK: One file

    @Test("A Lossless song's one file is read by ranges as it is, and its expired address is asked for again")
    func btsFile() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        // Larger than the reader's first probe, so the rest is read by ranges after the address expires.
        let source = try Data(contentsOf: FakeTidal.fixture("dash/hires/source.flac"))
        rig.server.change { $0.mediaSet["99900004"] = "hires" }
        let reader = try await open(rig, "99900004")
        let file = try #require(reader as? TidalFileReader)
        #expect(file.fileExtension == "flac" && file.tier == .lossless && file.size == Int64(source.count))
        let start = try await Task.detached { try reader.read(at: 0, count: 1000) }.value
        #expect(start == source.prefix(1000))
        rig.server.change { $0.mediaVersion = 2 }
        let rest = try await readAll(reader, from: 1000)
        #expect(rest == source.subdata(in: 1000..<source.count))
        #expect(rig.server.requests("/v1/tracks/99900004/playbackinfopostpaywall").last?.query["audioquality"] == "LOSSLESS")
        #expect(!reader.changedSinceOpen)
    }
}
