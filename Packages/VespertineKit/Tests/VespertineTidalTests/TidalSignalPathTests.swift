//
// Vespertine: what the signal path says of a TIDAL song, through the streaming core, against the fake TIDAL. The tier that
// arrived is shown as it is, never as "converted by the server": a FLAC-listed song played at High is AAC by the listener's
// choice; rewrapped DASH FLAC keeps its frames, so it may still be bit-perfect; a tier TIDAL refused is said; Dolby Atmos is
// passed on for the system's player; a protected stream is refused in words.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL signal path")
struct TidalSignalPathTests {
    struct Rig {
        let server: FakeTidal
        let core: StreamingCore
        let account: String
        let directory: URL
    }

    /// TIDAL on, signed in on its page, the collection synced (so each song has its listing).
    private func rig() async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let directory = FileManager.default.temporaryDirectory.appending(path: "tidal-path-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: directory.appending(path: "library.sqlite"))
        let core = StreamingCore(database: database, credentials: MemoryCredentialStore())
        core.register(TidalProvider.descriptor(credentials: FakeTidal.credentials, endpoints: server.endpoints, allowsLoopbackHTTP: true))
        core.setEnabled([Tidal.providerID])
        let account = try core.addAccount(Tidal.providerID, name: Tidal.name)
        let provider = try #require(core.provider(Tidal.providerID, account: account))
        let challenge = try await provider.beginSignIn(.browser)
        guard case .browser(let url, _) = challenge else { throw StreamingError.unsupported }
        _ = try await provider.finishSignIn(challenge, .redirect(server.approve(url)))
        _ = try await core.sync(Tidal.providerID, account: account)
        return Rig(server: server, core: core, account: account, directory: directory)
    }

    private func finish(_ rig: Rig) {
        rig.core.setEnabled([])
        rig.server.stop()
        try? FileManager.default.removeItem(at: rig.directory)
    }

    /// Opens a song through the core, as the playback cache does, and answers what the core found.
    private func play(_ rig: Rig, _ id: String) async throws -> (reader: any RemoteCacheReader, finding: StreamFindings.Finding) {
        let ref = StreamLocation.Ref(provider: Tidal.providerID, account: rig.account, id: id)
        let core = rig.core
        let reader = try await Task.detached { try core.open(ref) }.value
        return (reader, try #require(StreamFindings.finding(cacheKey: ref.cacheKey)))
    }

    @Test("Max: rewrapped DASH FLAC, not converted, may be bit-perfect, and the row says exactly what arrived")
    func maxRewrapped() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (_, finding) = try await play(rig, "99900002")
        let delivery = try #require(finding.delivery)
        #expect(!finding.converted)
        #expect(StreamVerdict.mayBeBitPerfect(mode: .engine, converted: finding.converted))
        #expect(delivery.quality == .max && delivery.rewrapped && !delivery.steppedDown)
        #expect(delivery.title == "From TIDAL")
        #expect(delivery.summary == "Max (24-bit/96 kHz, FLAC, rewrapped from DASH)")
        #expect(delivery.note == nil)
    }

    @Test("A FLAC-listed song played at High arrives as AAC by the listener's choice: shown as High, never as converted")
    func highIsNotConverted() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        // Listed as FLAC (the song's best tier).
        let listed = try rig.core.database.streamedListing(location: StreamLocation.Ref(provider: Tidal.providerID, account: rig.account, id: "99900002").location)
        #expect(listed?.suffix == "flac")
        rig.core.setQualityCeiling(.high, for: Tidal.providerID)
        let (reader, finding) = try await play(rig, "99900002")
        #expect(reader.fileExtension == "m4a")
        #expect(!finding.converted, "the old rule (listed suffix against the stream) would have said converted")
        #expect(StreamVerdict.isConverted(listed: StreamListing(size: 0, suffix: "flac"), size: reader.size, fileExtension: "m4a"), "as it did")
        let delivery = try #require(finding.delivery)
        #expect(delivery.quality == .high && delivery.asked == .high && delivery.codec == "AAC")
        #expect(delivery.summary == "High (AAC)")
        // Lossless as one FLAC file.
        rig.core.setQualityCeiling(.lossless, for: Tidal.providerID)
        let (_, cd) = try await play(rig, "99900002")
        #expect(cd.delivery?.summary == "Lossless (16-bit/44.1 kHz, FLAC)" && !cd.converted)
    }

    @Test("What arrived not being what TIDAL said it sent is still converted")
    func mismatchIsConverted() {
        let flac = StreamDelivery(service: "TIDAL", quality: .lossless, asked: .lossless, codec: "FLAC", bitDepth: 16, sampleRate: 44_100, fileExtension: "flac")
        #expect(!StreamVerdict.isConverted(listed: StreamListing(size: 999, suffix: "flac"), size: 5, fileExtension: "flac", delivery: flac),
                "a tiered service lists no file size to hold the stream to")
        #expect(StreamVerdict.isConverted(listed: StreamListing(), size: 5, fileExtension: "mp3", delivery: flac))
        #expect(StreamVerdict.isConverted(listed: StreamListing(size: 999, suffix: "flac"), size: 5, fileExtension: "flac", delivery: nil),
                "a server that sends its file is held to its listing, as before")
    }

    @Test("A tier TIDAL refuses is stepped down from, and the row says so")
    func steppedDown() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        rig.server.change { $0.playback["99900002"] = [.hiResLossless: .refuse(status: 403, subStatus: 4005)] }
        let (_, finding) = try await play(rig, "99900002")
        let delivery = try #require(finding.delivery)
        #expect(delivery.quality == .lossless && delivery.asked == .max && delivery.steppedDown)
        #expect(delivery.note == "TIDAL didn’t send Max for this song, so a lower tier played.")
        #expect(!finding.converted)
    }

    @Test("A song TIDAL has only at Lossless or High, asked for at Max, is not called a step down")
    func bestTheSongHas() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        let (_, lossless) = try await play(rig, "99900004")
        let cd = try #require(lossless.delivery)
        #expect(cd.quality == .lossless && !cd.steppedDown && cd.note == nil)
        let (_, high) = try await play(rig, "99900006")
        let aac = try #require(high.delivery)
        #expect(aac.quality == .high && !aac.steppedDown && aac.note == nil)
    }

    @Test("Dolby Atmos is passed on as fragmented MP4 for the system's player, and a protected stream is refused in words")
    func atmosAndProtected() async throws {
        let rig = try await rig()
        defer { finish(rig) }
        rig.server.change {
            $0.atmos.insert("99900002")
            $0.manifests["99900002"] = rig.server.defaultManifest("99900002", codecs: "ec-3")
        }
        let (reader, finding) = try await play(rig, "99900002")
        #expect(reader.fileExtension == "m4a" && (reader as? TidalDASHReader)?.rewraps == false)
        let delivery = try #require(finding.delivery)
        #expect(delivery.isAtmos && delivery.codec == "E-AC-3" && delivery.bitDepth == nil)
        #expect(delivery.summary == "Dolby Atmos (96 kHz, E-AC-3)")

        // Every tier protected.
        rig.server.change {
            $0.manifests["99900002"] = rig.server.defaultManifest("99900002", protected: true)
            $0.playback["99900002"] = [.lossless: .bts(codec: "flac", mime: "audio/flac", urls: ["https://example.invalid/x.flac"], encryption: "OLD_AES"),
                                       .high: .bts(codec: "mp4a.40.2", mime: "audio/mp4", urls: ["https://example.invalid/x.m4a"], encryption: "OLD_AES"),
                                       .low: .bts(codec: "mp4a.40.2", mime: "audio/mp4", urls: ["https://example.invalid/x.m4a"], encryption: "OLD_AES")]
        }
        let ref = StreamLocation.Ref(provider: Tidal.providerID, account: rig.account, id: "99900002")
        let core = rig.core
        do {
            _ = try await Task.detached { try core.open(ref) }.value
            Issue.record("a protected stream opened")
        } catch {
            #expect(error.localizedDescription == "TIDAL sent a protected stream, which Vespertine can’t play.")
        }
    }
}
