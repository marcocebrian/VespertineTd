//
// Vespertine: TIDAL (unofficial, beta). The client credentials TIDAL's sign-in asks for. TIDAL gives open-source players no
// client of their own, so none is in the repository. A release build may carry one in a git-ignored resource
// (TidalClient.json), and a listener may give their own, pasted or imported into Application Support, which then wins.
// Without either the provider says "Not available in this build" (docs/STREAMING.md, rule 2).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineStreaming

/// What TIDAL knows Vespertine's sign-in by. Two clients, as TIDAL's own apps have: one for a code typed on TIDAL's site,
/// one for TIDAL's own sign-in page (PKCE), which is the one TIDAL sends hi-res to.
public struct TidalClientCredentials: Sendable, Equatable {
    public struct Client: Sendable, Equatable {
        public var id: String
        /// Some clients have none; TIDAL asks for it when a token is refreshed.
        public var secret: String?

        public init(id: String, secret: String? = nil) {
            self.id = id
            self.secret = secret
        }
    }

    /// Where TIDAL's page sends the browser at the end of a sign-in, when the client file names none. Not a secret: it is
    /// the address TIDAL's own Android app is registered with, and the window catches it without loading it.
    public static let defaultRedirectURI = "https://tidal.com/android/login/auth"

    /// For the device-code sign-in. TIDAL sends what it signs in at most CD quality (Lossless).
    public var deviceCode: Client?
    /// For the sign-in on TIDAL's own page.
    public var pkce: Client?
    /// Where the page ends, for `pkce`.
    public var redirectURI: String

    public init(deviceCode: Client? = nil, pkce: Client? = nil, redirectURI: String = TidalClientCredentials.defaultRedirectURI) {
        self.deviceCode = deviceCode
        self.pkce = pkce
        self.redirectURI = redirectURI
    }

    /// The ways of signing in these credentials allow, the recommended first: the page (Max) before the code (Lossless).
    public var methods: [SignInMethod] {
        var methods: [SignInMethod] = []
        if pkce != nil { methods.append(.browser) }
        if deviceCode != nil { methods.append(.deviceCode) }
        return methods
    }

    /// The best these credentials can be sent: Max with TIDAL's page, Lossless with the code only.
    public var bestQuality: StreamQuality { pkce != nil ? .max : .lossless }
}

/// Why a client file was refused. The file's contents are never repeated in it.
public enum TidalConfigError: Error, LocalizedError, Equatable, Sendable {
    case unreadable
    case noClient
    case badRedirect

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            String(localized: "That isn’t a TIDAL client file. It should be JSON with a client id.", comment: "The listener pasted or imported a file that is not a TIDAL client description.")
        case .noClient:
            String(localized: "The file has no usable client id.", comment: "A TIDAL client file was read, but its client ids are missing or empty.")
        case .badRedirect:
            String(localized: "The file’s redirect address isn’t an https address.", comment: "A TIDAL client file names a sign-in redirect that is not https.")
        }
    }
}

public enum TidalConfig {
    /// The git-ignored resource of a release build: TidalClient.json in the app's resources.
    public static let bundledResource = (name: "TidalClient", extension: "json")
    /// The listener's own file, in Application Support/Vespertine.
    public static let listenerFileName = "tidal-client.json"
    /// A client file is a few hundred bytes; anything this big is not one.
    static let maximumFileSize = 64 * 1024

    public enum Origin: String, Sendable, Equatable {
        /// The listener's own file.
        case listener
        /// The release build's.
        case bundled
    }

    public enum Availability: Sendable, Equatable {
        case available(TidalClientCredentials, origin: Origin)
        /// Neither the build nor the listener has a client.
        case notAvailable

        public var credentials: TidalClientCredentials? {
            if case .available(let credentials, _) = self { credentials } else { nil }
        }

        /// The credentials, or `StreamingError.notAvailableInThisBuild`.
        public func require() throws -> TidalClientCredentials {
            guard let credentials else { throw StreamingError.notAvailableInThisBuild }
            return credentials
        }
    }

    /// Application Support/Vespertine/tidal-client.json for this user.
    public static func defaultListenerFile() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return support.appending(path: "Vespertine", directoryHint: .isDirectory).appending(path: listenerFileName)
    }

    /// The release build's resource in `bundle`, when it has one.
    public static func bundledFile(in bundle: Bundle) -> URL? {
        bundle.url(forResource: bundledResource.name, withExtension: bundledResource.extension)
    }

    /// Which client to sign in with: the listener's own file when it is there and readable, else the build's. Reads two
    /// local files at most; nothing is sent anywhere.
    public static func availability(bundled: URL?, listener: URL?) -> Availability {
        if let listener, let credentials = try? read(listener) { return .available(credentials, origin: .listener) }
        if let bundled, let credentials = try? read(bundled) { return .available(credentials, origin: .bundled) }
        return .notAvailable
    }

    static func read(_ url: URL) throws -> TidalClientCredentials {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= maximumFileSize else { throw TidalConfigError.unreadable }
        return try parse(try Data(contentsOf: url))
    }

    /// Reads a client file. Two shapes are taken:
    ///
    ///     {"deviceCode": {"clientId": "…", "clientSecret": "…"}, "pkce": {"clientId": "…"}, "redirectUri": "https://…"}
    ///     {"clientId": "…", "clientSecret": "…", "pkceClientId": "…", "pkceClientSecret": "…"}
    ///
    /// The second is the flat shape other TIDAL players write; its first client is the device-code one.
    public static func parse(_ data: Data) throws -> TidalClientCredentials {
        guard data.count <= maximumFileSize, let object = try? JSONSerialization.jsonObject(with: data), let top = object as? [String: Any] else {
            throw TidalConfigError.unreadable
        }
        func client(_ dictionary: [String: Any]?, id idKey: String = "clientId", secret secretKey: String = "clientSecret") -> TidalClientCredentials.Client? {
            guard let dictionary, let id = clean(dictionary[idKey]) else { return nil }
            return .init(id: id, secret: clean(dictionary[secretKey]))
        }
        var credentials = TidalClientCredentials(
            deviceCode: client(top["deviceCode"] as? [String: Any]) ?? client(top),
            pkce: client(top["pkce"] as? [String: Any]) ?? client(top, id: "pkceClientId", secret: "pkceClientSecret"))
        if let redirect = top["redirectUri"] ?? top["redirectURI"] {
            guard let text = clean(redirect), let url = URL(string: text), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
                throw TidalConfigError.badRedirect
            }
            credentials.redirectURI = text
        }
        guard credentials.deviceCode != nil || credentials.pkce != nil else { throw TidalConfigError.noClient }
        return credentials
    }

    /// A value that can be sent as a client id or secret: a string of printable ASCII, at most 512 characters.
    private static func clean(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 512,
              text.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7e }) else { return nil }
        return text
    }

    /// Checks a client file the listener pasted or imported and writes it to `url`, readable by this user only (0600, in a
    /// 0700 folder). One that can't be read is refused before anything is written, so a working file is never replaced by
    /// a broken one.
    @discardableResult
    public static func install(_ data: Data, at url: URL) throws -> TidalClientCredentials {
        let credentials = try parse(data)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: staging.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staging)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return credentials
    }

    /// Deletes the listener's own file, so the build's client (if any) is used again.
    public static func removeListenerFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
