//
// Vespertine: songs macOS's own player plays from a protected stream (FairPlay). The engine asks, before it opens a song,
// whoever registered the song's address scheme; the key request's content id is the host of its skd:// address.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio

@Suite("Protected streams")
struct ProtectedStreamTests {
    final class Stream: ProtectedStream, @unchecked Sendable {
        let playlist: URL
        let rendering = SystemRendering(format: DolbyAtmos.codecName, objectLayout: nil, spatial: false, protected: true)
        var failures: [String] = []
        init(_ playlist: URL) { self.playlist = playlist }
        func certificate() async throws -> Data { Data() }
        func contentKey(for request: Data) async throws -> Data { request }
        func couldNotPlay(_ error: any Error) { failures.append(error.localizedDescription) }
    }

    @Test("A registered scheme is asked; another scheme, or none registered, opens nothing")
    func registry() throws {
        let scheme = "vespertine-protected-test"
        let stream = Stream(URL(string: "https://example.com/master.m3u8")!)
        ProtectedStreams.register(scheme: scheme) { url in url.host == "song" ? stream : nil }
        defer { ProtectedStreams.unregister(scheme: scheme) }
        #expect(try ProtectedStreams.open(URL(string: "\(scheme)://song/1")!) === stream)
        #expect(try ProtectedStreams.open(URL(string: "\(scheme)://other/1")!) == nil)
        #expect(try ProtectedStreams.open(URL(fileURLWithPath: "/tmp/a.flac")) == nil)
        ProtectedStreams.unregister(scheme: scheme)
        #expect(try ProtectedStreams.open(URL(string: "\(scheme)://song/1")!) == nil)
    }

    @Test("The FairPlay content id is the host of the key's skd:// address; anything else has none")
    func contentIdentifier() {
        #expect(FairPlay.contentIdentifier("skd://02A1111DF6685BC03F155340EC0DFE0C") == Data("02A1111DF6685BC03F155340EC0DFE0C".utf8))
        #expect(FairPlay.contentIdentifier("https://example.com/key") == nil)
        #expect(FairPlay.contentIdentifier("skd://") == nil)
        #expect(FairPlay.contentIdentifier(nil) == nil)
    }

    @Test("An output that can't take the stream is told to the scheme's service, so the song's ordinary stream can say why (a speaker group)")
    func declined() {
        let scheme = "vespertine-declined-test"
        let told = Locked<[String]>([])
        ProtectedStreams.register(scheme: scheme, { _ in nil }, declined: { url, reason in told.withLock { $0.append("\(url.host ?? "")/\(reason)") } })
        defer { ProtectedStreams.unregister(scheme: scheme) }
        ProtectedStreams.decline(URL(string: "\(scheme)://song/1")!, because: .speakerGroup)
        ProtectedStreams.decline(URL(string: "other-scheme://song/2")!, because: .speakerGroup)
        ProtectedStreams.decline(URL(fileURLWithPath: "/tmp/a.flac"), because: .speakerGroup)
        #expect(told.withLock { $0 } == ["song/speakerGroup"])
        // A scheme registered without a decliner is simply not told.
        ProtectedStreams.register(scheme: scheme) { _ in nil }
        ProtectedStreams.decline(URL(string: "\(scheme)://song/3")!, because: .speakerGroup)
        #expect(told.withLock { $0.count } == 1)
    }
}
