//
// Vespertine: how TIDAL is asked to play a song, against the fake TIDAL. One file (BTS) and DASH; the ceiling and the sign-in's
// limit; a tier at a time down when one is refused, encrypted or unreadable; a preview, a protected stream and a song TIDAL
// doesn't have refused in words; and the MPD reader: its templates, timelines, base addresses and refusals.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL streams")
struct TidalStreamTests {
    struct Rig {
        let server: FakeTidal
        let resolver: TidalStreamResolver
        let events: Locked<[RequestGate.Event]>
    }

    private func rig() async throws -> Rig {
        let server = try await FakeTidal()
        try server.loadCatalogue()
        let store = MemoryCredentialStore()
        let clock = TestClock()
        let events = Locked<[RequestGate.Event]>([])
        let gate = RequestGate(onEvent: { event in events.withLock { $0.append(event) } })
        let pair = server.issue()
        let credential = TidalCredential(method: .page, clientID: FakeTidal.pkceClient.id, userID: FakeTidal.userID, countryCode: "NL",
                                         accessToken: pair.access, refreshToken: pair.refresh, expiresAt: clock.now.addingTimeInterval(3600))
        try store.save(try JSONEncoder().encode(credential), provider: Tidal.providerID, account: "acct")
        let http = TidalHTTP(session: TidalHTTP.makeSession(timeout: 20), gate: gate)
        let auth = TidalAuth(account: "acct", store: store, client: FakeTidal.credentials, endpoints: server.endpoints, http: http,
                             now: { clock.now }, pause: { _ in })
        let client = TidalClient(auth: auth, http: http, endpoints: server.endpoints)
        return Rig(server: server, resolver: TidalStreamResolver(client: client, allowsLoopbackHTTP: true), events: events)
    }

    private func asked(_ server: FakeTidal, _ id: String) -> [String?] {
        server.requests("/v1/tracks/\(id)/playbackinfopostpaywall").map { $0.query["audioquality"] }
    }

    // MARK: What arrives

    @Test("Lossless arrives as one FLAC file, asked for in full, for streaming, ahead of everything else")
    func losslessFile() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let stream = try await rig.resolver.resolve("99900004", ceiling: .lossless)
        #expect(stream.delivery == .file(URL(string: "http://127.0.0.1:\(rig.server.port)/media/99900004.flac")!))
        #expect(stream.tier == .lossless)
        #expect(stream.codec == "flac")
        #expect(stream.fileExtension == "flac")
        #expect(!stream.isRewrapped)
        #expect(stream.bitDepth == 16 && stream.sampleRate == 44_100)
        #expect(stream.trackGain == -7.25 && stream.albumGain == -7.5)
        let request = try #require(rig.server.requests("/v1/tracks/99900004/playbackinfopostpaywall").first)
        #expect(request.query["playbackmode"] == "STREAM" && request.query["assetpresentation"] == "FULL" && request.query["countryCode"] == "NL")
        #expect(rig.events.withLock { $0 }.contains(.started(.playback)))
    }

    @Test("Max arrives as DASH FLAC at 24/96, its segments named from the template, to be rewrapped as FLAC")
    func hiResDASH() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let stream = try await rig.resolver.resolve("99900001", ceiling: .max)
        #expect(stream.tier == .hiResLossless)
        #expect(stream.isRewrapped)
        #expect(stream.fileExtension == "flac")
        #expect(stream.bitDepth == 24 && stream.sampleRate == 96_000)
        guard case .dash(let mpd) = stream.delivery else { Issue.record("not DASH"); return }
        #expect(mpd.codecs == "flac")
        #expect(mpd.timescale == 96_000)
        #expect(mpd.segments.count == 3)
        #expect(mpd.totalDuration == 120_000)
        let base = "http://127.0.0.1:\(rig.server.port)/media/99900001"
        #expect(mpd.initialization.absoluteString == "\(base)/0.mp4?token=t&v=1", "an &amp; in the manifest is an & in the address")
        #expect(mpd.segments.map(\.url.absoluteString) == (1...3).map { "\(base)/\($0).mp4?token=t&v=1" })
        #expect(mpd.segments.map(\.start) == [0, 40_960, 81_920])
    }

    @Test("A hi-res song resolved on the fake TIDAL and fetched segment by segment rewraps to the source file's frames")
    func resolvedAndRewrapped() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let stream = try await rig.resolver.resolve("99900001", ceiling: .max)
        guard case .dash(let mpd) = stream.delivery else { Issue.record("not DASH"); return }
        func fetch(_ url: URL) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            return data
        }
        var segments: [Data] = []
        for segment in mpd.segments { segments.append(try await fetch(segment.url)) }
        let file = try DASHFLAC.rewrap(initSegment: try await fetch(mpd.initialization), segments: segments, totalSamples: mpd.totalDuration)
        let source = try DASHFLACTests.set("hires").source
        let start = try DASHFLACTests.audioStart(source)
        #expect(file.subdata(in: 42..<file.count) == source.subdata(in: start..<source.count))
        #expect(try DASHFLAC.track(initSegment: try await fetch(mpd.initialization)).streamInfo.totalSamples == UInt64(mpd.totalDuration))
    }

    @Test("Asking Max of a song TIDAL has only at Lossless takes the Lossless TIDAL sends, as the best the song has (not a step down)")
    func tidalSendsLess() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let stream = try await rig.resolver.resolve("99900004", ceiling: .max)
        #expect(stream.asked == .lossless, "one answer, no refusal: Lossless is this song's best")
        #expect(stream.tier == .lossless)
        #expect(asked(rig.server, "99900004") == ["HI_RES_LOSSLESS"])
    }

    @Test("A device-code sign-in asks Lossless first whatever the ceiling; a High ceiling asks AAC")
    func limitAndCeiling() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        #expect(try await rig.resolver.resolve("99900001", ceiling: .max, limit: .lossless).tier == .lossless)
        #expect(asked(rig.server, "99900001") == ["LOSSLESS"])
        let lossy = try await rig.resolver.resolve("99900002", ceiling: .high)
        #expect(lossy.tier == .high)
        #expect(lossy.codec == "mp4a.40.2")
        #expect(lossy.fileExtension == "m4a")
        #expect(lossy.bitDepth == nil)
    }

    // MARK: Stepping down

    @Test("An encrypted tier is passed over for the next one down, and what played is what is said")
    func encryptedStepsDown() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.manifests["99900001"] = rig.server.defaultManifest("99900001", protected: true) }
        let stream = try await rig.resolver.resolve("99900001", ceiling: .max)
        #expect(stream.tier == .lossless)
        #expect(stream.asked == .hiResLossless)
        #expect(asked(rig.server, "99900001") == ["HI_RES_LOSSLESS", "LOSSLESS"])

        rig.server.change { $0.playback["99900004"] = [.lossless: .bts(codec: "flac", mime: "audio/flac", urls: ["https://cdn.example/a.flac"], encryption: "OLD_AES")] }
        #expect(try await rig.resolver.resolve("99900004", ceiling: .lossless).tier == .high)
    }

    @Test("When every tier is protected the song is refused with a sentence, never played around")
    func allProtected() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        let locked = FakeTidal.Playback.bts(codec: "flac", mime: "audio/flac", urls: ["https://cdn.example/a.flac"], encryption: "OLD_AES")
        rig.server.change { state in state.playback["99900004"] = Dictionary(uniqueKeysWithValues: TidalTier.allCases.map { ($0, locked) }) }
        await #expect(throws: StreamingError.protectedStream(service: "TIDAL")) { try await rig.resolver.resolve("99900004", ceiling: .max) }
        #expect(asked(rig.server, "99900004") == ["HI_RES_LOSSLESS", "LOSSLESS", "HIGH", "LOW"])
        #expect(StreamingError.protectedStream(service: "TIDAL").errorDescription == "TIDAL sent a protected stream, which Vespertine can’t play.")
    }

    @Test("A tier TIDAL refuses for the asset is stepped down from; a song it doesn't have here is refused at once")
    func refusedTier() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.playback["99900001"] = [.hiResLossless: .refuse(status: 401, subStatus: 4005)] }
        #expect(try await rig.resolver.resolve("99900001", ceiling: .max).tier == .lossless)

        await #expect(throws: StreamingError.notStreamable(service: "TIDAL")) { try await rig.resolver.resolve("12345678", ceiling: .max) }
        #expect(asked(rig.server, "12345678") == ["HI_RES_LOSSLESS"])

        let refused = FakeTidal.Playback.refuse(status: 403, subStatus: 4032)
        rig.server.change { state in state.playback["99900005"] = Dictionary(uniqueKeysWithValues: TidalTier.allCases.map { ($0, refused) }) }
        await #expect(throws: StreamingError.notStreamable(service: "TIDAL")) { try await rig.resolver.resolve("99900005", ceiling: .lossless) }
    }

    @Test("A preview is refused outright, without asking any other tier")
    func preview() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.playback["99900004"] = [.lossless: .preview] }
        await #expect(throws: StreamingError.previewOnly(service: "TIDAL")) { try await rig.resolver.resolve("99900004", ceiling: .lossless) }
        #expect(asked(rig.server, "99900004") == ["LOSSLESS"])
    }

    @Test("A manifest Vespertine can't read is stepped down from, and with none readable the answer is called unreadable")
    func unreadable() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change { $0.manifests["99900001"] = rig.server.defaultManifest("99900001").replacingOccurrences(of: "$Number$", with: "$SubNumber$") }
        #expect(try await rig.resolver.resolve("99900001", ceiling: .max).tier == .lossless, "an unknown template is refused, not guessed")

        rig.server.change { state in state.playback["99900006"] = Dictionary(uniqueKeysWithValues: TidalTier.allCases.map { ($0, .unknownManifest) }) }
        await #expect(throws: StreamingError.malformedAnswer) { try await rig.resolver.resolve("99900006", ceiling: .high) }
        #expect(asked(rig.server, "99900006") == ["HIGH", "LOW"])

        rig.server.change { $0.playback["99900004"] = [.lossless: .bts(codec: "flac", mime: "audio/flac", urls: ["http://cdn.example/a.flac"], encryption: "NONE")] }
        #expect(try await rig.resolver.resolve("99900004", ceiling: .lossless).tier == .high, "plain http from the internet is not taken")
    }

    @Test("Asking again for exactly one tier keeps the format: no step down")
    func exactly() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        #expect(try await rig.resolver.resolve("99900001", exactly: .hiResLossless).isRewrapped)
        rig.server.change { $0.playback["99900001"] = [.hiResLossless: .refuse(status: 401, subStatus: 4005)] }
        await #expect(throws: StreamingError.notStreamable(service: "TIDAL")) { try await rig.resolver.resolve("99900001", exactly: .hiResLossless) }
        #expect(asked(rig.server, "99900001") == ["HI_RES_LOSSLESS", "HI_RES_LOSSLESS"])
        await #expect(throws: StreamingError.malformedAnswer) { try await rig.resolver.resolve("../1", ceiling: .max) }
    }

    @Test("An Atmos answer is told for what it is, E-AC-3 named one way, for the system's player")
    func atmos() async throws {
        let rig = try await rig()
        defer { rig.server.stop() }
        rig.server.change {
            $0.manifests["99900002"] = rig.server.defaultManifest("99900002", codecs: "eac3")
            $0.atmos.insert("99900002")
        }
        let stream = try await rig.resolver.resolve("99900002", ceiling: .max)
        #expect(stream.isAtmos)
        #expect(stream.codec == "ec-3")
        #expect(stream.fileExtension == "m4a")
        #expect(!stream.isRewrapped)
        #expect(stream.bitDepth == nil)
    }

    // MARK: The MPD reader

    private func mpd(_ template: String, timeline: String = #"<SegmentTimeline><S d="100" r="1"/></SegmentTimeline>"#, extra: String = "",
                     representation: String = #"id="rep 1" codecs="flac" bandwidth="1411000" audioSamplingRate="44100""#) -> Data {
        Data("""
        <?xml version="1.0"?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT2S">
          <Period>\(extra)
            <AdaptationSet contentType="audio" mimeType="audio/mp4">
              <Representation \(representation)>
                <SegmentTemplate timescale="100" startNumber="7" initialization="https://cdn.example/init.mp4" media="\(template)">\(timeline)</SegmentTemplate>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """.utf8)
    }

    @Test("Templates: $Number$, a padded $Number%05d$, $Time$, $RepresentationID$, $Bandwidth$ and $$")
    func templates() throws {
        let numbered = try DASHManifestParser.parse(mpd("https://cdn.example/$Number%05d$.mp4"))
        #expect(numbered.segments.map(\.url.absoluteString) == ["https://cdn.example/00007.mp4", "https://cdn.example/00008.mp4"])
        let timed = try DASHManifestParser.parse(mpd("https://cdn.example/t$Time$-$Bandwidth$.m4s"))
        #expect(timed.segments.map(\.url.lastPathComponent) == ["t0-1411000.m4s", "t100-1411000.m4s"])
        #expect(try DASHManifestParser.expand("a/$RepresentationID$/$$/$Number$", number: 3, time: 0, representationID: "rep", bandwidth: nil) == "a/rep/$/3")
        #expect(try DASHManifestParser.expand("$Number%d$-$Time%03d$", number: 3, time: 4, representationID: nil, bandwidth: nil) == "3-004")
        #expect(try DASHManifestParser.expand("$Number%02d$", number: 1234, time: 0, representationID: nil, bandwidth: nil) == "1234",
                "a width is a least, never a cut")
    }

    @Test("An identifier or format the standard doesn't define is refused, not guessed")
    func unknownTemplates() {
        for template in ["$SubNumber$", "$Number%05x$", "$Number%5d$", "$Number", "$Time%0Ad$", "$RepresentationID%02d$"] {
            #expect(throws: DASHRefusal.self) { try DASHManifestParser.expand(template, number: 1, time: 0, representationID: "r", bandwidth: 1) }
        }
        #expect(throws: DASHRefusal.unknownTemplate("https://cdn.example/$Bandwidth$.mp4")) {
            try DASHManifestParser.parse(mpd("https://cdn.example/$Bandwidth$.mp4", representation: #"id="r" codecs="flac""#))
        }
    }

    @Test("A timeline with times and repeats, and a fixed duration up to the presentation's end, give the right segments")
    func timelines() throws {
        let timeline = #"<SegmentTimeline><S t="50" d="200" r="2"/><S d="80"/></SegmentTimeline>"#
        let manifest = try DASHManifestParser.parse(mpd("https://cdn.example/$Time$.mp4", timeline: timeline))
        #expect(manifest.segments.map(\.start) == [50, 250, 450, 650])
        #expect(manifest.segments.map(\.duration) == [200, 200, 200, 80])
        #expect(manifest.totalDuration == 680)
        #expect(manifest.duration == 2)
        #expect(manifest.sampleRate == 44_100)
        #expect(manifest.representationID == "rep 1")

        let fixed = Data(String(decoding: mpd("https://cdn.example/$Number$.mp4", timeline: ""), as: UTF8.self)
            .replacingOccurrences(of: #"timescale="100""#, with: #"timescale="100" duration="75""#).utf8)
        let byDuration = try DASHManifestParser.parse(fixed)
        #expect(byDuration.segments.map(\.duration) == [75, 75, 50])
        #expect(byDuration.segments.first?.url.lastPathComponent == "7.mp4")
    }

    @Test("A relative segment address is taken against the BaseURL; plain http from the internet is refused")
    func addresses() throws {
        let relative = try DASHManifestParser.parse(mpd("seg/$Number$.mp4", extra: "<BaseURL>https://cdn.example/track/</BaseURL>"))
        #expect(relative.segments.first?.url.absoluteString == "https://cdn.example/track/seg/7.mp4")
        #expect(throws: DASHRefusal.unreadable) { try DASHManifestParser.parse(mpd("seg/$Number$.mp4")) }
        #expect(throws: DASHRefusal.insecureAddress) { try DASHManifestParser.parse(mpd("http://cdn.example/$Number$.mp4")) }
        #expect(try DASHManifestParser.parse(mpd("http://127.0.0.1:8080/$Number$.mp4"), allowsLoopbackHTTP: true).segments.count == 2)
        #expect(throws: DASHRefusal.insecureAddress) { try DASHManifestParser.parse(mpd("http://127.0.0.1:8080/$Number$.mp4")) }
    }

    @Test("Protected, entity-laden, oversized and other layouts are refused")
    func refusals() {
        #expect(throws: DASHRefusal.protected) {
            try DASHManifestParser.parse(mpd("https://cdn.example/$Number$.mp4", extra: "", representation: #"id="r" codecs="flac"><ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/"#))
        }
        let entity = Data(#"<?xml version="1.0"?><!DOCTYPE MPD [<!ENTITY x SYSTEM "file:///etc/passwd">]><MPD>&x;</MPD>"#.utf8)
        #expect(throws: DASHRefusal.unreadable) { try DASHManifestParser.parse(entity) }
        #expect(throws: DASHRefusal.unreadable) { try DASHManifestParser.parse(Data("<MPD><Period>".utf8)) }
        #expect(throws: DASHRefusal.unreadable) { try DASHManifestParser.parse(Data(count: (1 << 20) + 1)) }
        let list = Data(String(decoding: mpd("x"), as: UTF8.self).replacingOccurrences(of: "<SegmentTemplate", with: "<SegmentList><SegmentURL media=\"a\"/></SegmentList><SegmentTemplate").utf8)
        #expect(throws: DASHRefusal.unsupportedLayout) { try DASHManifestParser.parse(list) }
        let two = Data(String(decoding: mpd("https://cdn.example/$Number$.mp4"), as: UTF8.self)
            .replacingOccurrences(of: "</AdaptationSet>", with: #"<Representation id="b" codecs="flac"/></AdaptationSet>"#).utf8)
        #expect(throws: DASHRefusal.unsupportedLayout) { try DASHManifestParser.parse(two) }
    }

    @Test("ISO 8601 durations as manifests write them")
    func durations() {
        #expect(DASHManifestParser.seconds("PT3M5.123S") == 185.123)
        #expect(DASHManifestParser.seconds("PT1H") == 3600)
        #expect(DASHManifestParser.seconds("P1DT1S") == 86_401)
        #expect(DASHManifestParser.seconds("PT") == nil)
        #expect(DASHManifestParser.seconds("3M") == nil)
        #expect(DASHManifestParser.seconds("PT5") == nil)
    }
}
