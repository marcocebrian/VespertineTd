//
// Vespertine: where TIDAL's client credentials come from. The listener's own file wins over the build's; without either the
// provider is not available in this build; a file is checked before it is written, and is readable by this user only. No
// real client id is in these tests or anywhere in the repository.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineStreaming
@testable import VespertineTidal

@Suite("TIDAL client credentials")
struct TidalConfigTests {
    static let nested = #"{"deviceCode": {"clientId": "fixture-device", "clientSecret": "fixture-device-secret"}, "pkce": {"clientId": "fixture-pkce"}}"#
    static let flat = #"{"clientId": "flat-device", "clientSecret": "flat-secret", "pkceClientId": "flat-pkce", "pkceClientSecret": "flat-pkce-secret"}"#

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tidal-config-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, _ url: URL) throws -> URL {
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("The nested shape gives both clients, and the page's redirect defaults to TIDAL's own")
    func nested() throws {
        let credentials = try TidalConfig.parse(Data(Self.nested.utf8))
        #expect(credentials.deviceCode == .init(id: "fixture-device", secret: "fixture-device-secret"))
        #expect(credentials.pkce == .init(id: "fixture-pkce", secret: nil))
        #expect(credentials.redirectURI == TidalClientCredentials.defaultRedirectURI)
        #expect(credentials.methods == [.browser, .deviceCode])
        #expect(credentials.bestQuality == .max)
    }

    @Test("The flat shape other players write is read too")
    func flat() throws {
        let credentials = try TidalConfig.parse(Data(Self.flat.utf8))
        #expect(credentials.deviceCode == .init(id: "flat-device", secret: "flat-secret"))
        #expect(credentials.pkce == .init(id: "flat-pkce", secret: "flat-pkce-secret"))
    }

    @Test("Only a device-code client means Lossless at best and the code only; only a page client means Max and the page only")
    func methodsAndQuality() throws {
        let device = try TidalConfig.parse(Data(#"{"clientId": "fixture-device"}"#.utf8))
        #expect(device.methods == [.deviceCode])
        #expect(device.bestQuality == .lossless)
        let page = try TidalConfig.parse(Data(#"{"pkce": {"clientId": "fixture-pkce"}, "redirectUri": "https://example.invalid/done"}"#.utf8))
        #expect(page.methods == [.browser])
        #expect(page.bestQuality == .max)
        #expect(page.redirectURI == "https://example.invalid/done")
    }

    @Test("A file that isn't a client is refused, in words that don't repeat it")
    func refusals() {
        #expect(throws: TidalConfigError.unreadable) { try TidalConfig.parse(Data("not json".utf8)) }
        #expect(throws: TidalConfigError.unreadable) { try TidalConfig.parse(Data("[1, 2]".utf8)) }
        #expect(throws: TidalConfigError.noClient) { try TidalConfig.parse(Data("{}".utf8)) }
        #expect(throws: TidalConfigError.noClient) { try TidalConfig.parse(Data(#"{"clientId": "   "}"#.utf8)) }
        #expect(throws: TidalConfigError.noClient) { try TidalConfig.parse(Data(#"{"clientId": "has space"}"#.utf8)) }
        #expect(throws: TidalConfigError.noClient) { try TidalConfig.parse(Data(#"{"clientId": 42}"#.utf8)) }
        #expect(throws: TidalConfigError.badRedirect) { try TidalConfig.parse(Data(#"{"clientId": "a", "redirectUri": "http://example.invalid/"}"#.utf8)) }
        let huge = "{\"clientId\": \"a\", \"pad\": \"" + String(repeating: "x", count: 70_000) + "\"}"
        #expect(throws: TidalConfigError.unreadable) { try TidalConfig.parse(Data(huge.utf8)) }
        for error in [TidalConfigError.unreadable, .noClient, .badRedirect] {
            #expect(error.errorDescription?.contains("fixture") == false)
        }
    }

    @Test("The listener's own file wins over the build's; the build's is used without one; without either it's not available")
    func sources() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundled = try write(#"{"clientId": "bundled-device"}"#, folder.appending(path: "TidalClient.json"))
        let listener = folder.appending(path: "tidal-client.json")

        #expect(TidalConfig.availability(bundled: bundled, listener: listener) == .available(.init(deviceCode: .init(id: "bundled-device")), origin: .bundled))
        _ = try write(Self.nested, listener)
        guard case .available(let credentials, let origin) = TidalConfig.availability(bundled: bundled, listener: listener) else {
            Issue.record("not available")
            return
        }
        #expect(origin == .listener)
        #expect(credentials.deviceCode?.id == "fixture-device")

        // A broken file of the listener's leaves the build's in use.
        _ = try write("{", listener)
        #expect(TidalConfig.availability(bundled: bundled, listener: listener) == .available(.init(deviceCode: .init(id: "bundled-device")), origin: .bundled))

        let none = TidalConfig.availability(bundled: nil, listener: folder.appending(path: "missing.json"))
        #expect(none == .notAvailable)
        #expect(throws: StreamingError.notAvailableInThisBuild) { try none.require() }
        #expect(TidalConfig.availability(bundled: folder, listener: nil) == .notAvailable, "a folder is not a file")
    }

    @Test("Installing checks the file first, writes it for this user only, and never replaces a working file with a broken one")
    func install() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "Vespertine", directoryHint: .isDirectory).appending(path: TidalConfig.listenerFileName)
        let installed = try TidalConfig.install(Data(Self.nested.utf8), at: target)
        #expect(installed.pkce?.id == "fixture-pkce")
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: target.deletingLastPathComponent().path)
        #expect((folderAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        #expect(throws: TidalConfigError.noClient) { try TidalConfig.install(Data("{}".utf8), at: target) }
        #expect(try Data(contentsOf: target) == Data(Self.nested.utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        #expect(leftovers == [TidalConfig.listenerFileName])

        try TidalConfig.install(Data(Self.flat.utf8), at: target)
        #expect(TidalConfig.availability(bundled: nil, listener: target).credentials?.deviceCode?.id == "flat-device")
        TidalConfig.removeListenerFile(at: target)
        #expect(TidalConfig.availability(bundled: nil, listener: target) == .notAvailable)
    }

    @Test("The listener's file lives in Application Support/Vespertine, and the build's is TidalClient.json in the bundle")
    func places() {
        let file = TidalConfig.defaultListenerFile()
        #expect(file.lastPathComponent == "tidal-client.json")
        #expect(file.deletingLastPathComponent().lastPathComponent == "Vespertine")
        #expect(file.path.contains("Application Support"))
        #expect(TidalConfig.bundledFile(in: Bundle(for: BundleMarker.self)) == nil, "no client is built into the tests")
    }

    @Test("Both client files are git-ignored, so neither can be committed")
    func ignored() throws {
        // Tests/VespertineTidalTests/<this file> → the repository's top level.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let ignore = try String(contentsOf: root.appending(path: ".gitignore"), encoding: .utf8)
        let lines = Set(ignore.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        #expect(lines.contains("TidalClient.json"))
        #expect(lines.contains("tidal-client.json"))
    }
}

private final class BundleMarker {}
