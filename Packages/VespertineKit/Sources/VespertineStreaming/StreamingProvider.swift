//
// Vespertine: what a streaming provider is. A provider reads one account on one service or server: it lists the account's
// music, searches it, and opens a song as bytes the engine plays like a file. The rules every provider is held to are in
// docs/STREAMING.md and are enforced by StreamingCore, not left to each provider.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineLibrary

/// What a provider can do. The app shows only what is in here.
public struct ProviderCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let search = ProviderCapabilities(rawValue: 1 << 0)
    /// Lists the account's whole library, so its songs can sit beside the files.
    public static let library = ProviderCapabilities(rawValue: 1 << 1)
    public static let playlists = ProviderCapabilities(rawValue: 1 << 2)
    /// Reads and sets favorites (stars) on the account.
    public static let favorites = ProviderCapabilities(rawValue: 1 << 3)
    /// Can be told what was played. Off unless the listener turns it on.
    public static let playReports = ProviderCapabilities(rawValue: 1 << 4)
    /// Streams can be read from the middle (seeking without fetching everything before).
    public static let rangeRequests = ProviderCapabilities(rawValue: 1 << 5)
    /// Several accounts (servers) under the provider's one switch.
    public static let severalAccounts = ProviderCapabilities(rawValue: 1 << 6)
    /// Browses the service's whole catalogue, beyond the account's own library: search and album and artist pages that write
    /// nothing to the library until the listener adds something.
    public static let catalog = ProviderCapabilities(rawValue: 1 << 7)
    /// Plays a song's Dolby Atmos mix, which the service sends only as a protected stream, through macOS's own player
    /// (`ProtectedStreamProviding`). Behind the listener's own switch, on by default.
    public static let immersive = ProviderCapabilities(rawValue: 1 << 8)
}

/// A provider whose service sends some songs' Dolby Atmos mixes only as protected streams (FairPlay), which macOS's own player
/// plays (`.immersive`).
public protocol ProtectedStreamProviding: AnyObject {
    /// The protected stream to play `songID` from, or nil to play its ordinary stream. `allowed`: the listener's Atmos switch;
    /// off, nothing is asked of the service, and the ordinary stream says the song has a mix that is off here. Blocks.
    func openProtectedStream(_ songID: String, allowed: Bool) throws -> (any ProtectedStream)?
    /// The output can't take a protected stream (a speaker group), so `songID`'s ordinary stream plays: remembered, for the
    /// ordinary stream's signal path to say why, only when the song has a mix. Nothing is asked of the service; never blocks.
    /// Whether it was remembered (the song has a mix).
    @discardableResult
    func ordinaryStreamPlays(_ songID: String, because reason: ProtectedStreamRefusal) -> Bool
}

public extension ProtectedStreamProviding {
    @discardableResult
    func ordinaryStreamPlays(_ songID: String, because reason: ProtectedStreamRefusal) -> Bool { false }
}

/// How good a stream a service sends, for a provider that offers several. The listener chooses the most a provider may send
/// (its quality ceiling); the provider sends the best it has up to that, and the signal path says what arrived.
public enum StreamQuality: String, Sendable, Codable, CaseIterable, Comparable {
    /// Lossy (AAC at up to 320 kb/s and the like). Never bit-perfect to the master.
    case high
    /// Lossless at CD quality: 16-bit, 44.1 kHz.
    case lossless
    /// Lossless above CD quality, up to the service's best.
    case max

    private var rank: Int {
        switch self {
        case .high: 0
        case .lossless: 1
        case .max: 2
        }
    }

    public static func < (lhs: StreamQuality, rhs: StreamQuality) -> Bool { lhs.rank < rhs.rank }
}

/// How the listener signs in.
public enum ProviderAuthStyle: Sendable, Equatable {
    /// Typed into the sign-in fields: a server's address, a user name, and a password or key (`signIn(_:)`).
    case typed
    /// On the service's own terms: its own sign-in page, or a code typed on its site (`beginSignIn(_:)`, then
    /// `finishSignIn(_:_:)`). Vespertine never sees the password. `methods`: the ways offered, the recommended one first.
    case oauth(methods: [SignInMethod])

    public var methods: [SignInMethod] {
        if case .oauth(let methods) = self { methods } else { [] }
    }
}

public enum SignInMethod: String, Sendable, Equatable, CaseIterable {
    /// The service's own sign-in page, in a window of the app's that keeps nothing (no cookies, no cache).
    case browser
    /// A short code the listener types on the service's site, on any device (OAuth device authorization, RFC 8628).
    case deviceCode
}

/// What the listener is asked to do to sign in with `.oauth`.
public enum SignInChallenge: Sendable, Equatable {
    /// Type `userCode` at `verificationURL` before `expires`. The service is asked whether it was every `interval` seconds.
    case deviceCode(userCode: String, verificationURL: URL, expires: Date, interval: TimeInterval)
    /// Sign in on the page at `url`. It ends by going to an address that starts with `redirectPrefix`: that address, which
    /// is never loaded, carries the answer.
    case browser(url: URL, redirectPrefix: String)

    public var method: SignInMethod {
        switch self {
        case .deviceCode: .deviceCode
        case .browser: .browser
        }
    }
}

/// How the listener answered a challenge.
public enum SignInAnswer: Sendable, Equatable {
    /// The code is on screen: ask the service until it says yes or no, or the code expires.
    case waitForDeviceCode
    /// The sign-in page went to this address.
    case redirect(URL)
}

/// Who turns the provider's bytes into sound.
public enum ProviderPlaybackMode: Sendable, Equatable {
    /// The provider hands over the stream's bytes and Vespertine's engine plays them: the signal path is the engine's.
    case engine
    /// The provider's own player makes the sound (an SDK that gives no bytes). Vespertine never sees the samples, so such a
    /// song is never called bit-perfect, whatever the provider says of it.
    case external
}

/// Whether a provider's audio may be kept on disk.
public enum ProviderStoragePolicy: Sendable, Equatable {
    /// Only the transient playback cache, which is emptied as songs end and at quit. No offline copy, pin, copy or export.
    case transientCacheOnly
    /// The provider's terms allow keeping a copy. `termsReference` says where they do (a URL or a licence's name).
    case offlineAllowed(termsReference: String)

    public var allowsKeeping: Bool { if case .offlineAllowed = self { true } else { false } }
}

public enum ProviderSession: Sendable, Equatable {
    case signedOut
    /// `user` is the name the account goes by, for display.
    case signedIn(user: String)
}

/// What the listener types to sign in. Never stored as it is: the provider keeps what it needs in the Keychain.
public struct ProviderSignIn: Sendable {
    public enum Secret: Sendable {
        case apiKey(String)
        case password(String)
    }
    /// The server's address, for providers the listener runs themselves.
    public var server: String
    public var user: String
    public var secret: Secret

    public init(server: String, user: String, secret: Secret) {
        self.server = server
        self.user = user
        self.secret = secret
    }
}

/// An account's whole library as its provider lists it.
public struct ProviderLibrary: Sendable {
    public var songs: [StreamedSong]
    public var playlists: [StreamedPlaylist]
    /// The ids of the songs the account has starred.
    public var starred: Set<String>

    public init(songs: [StreamedSong] = [], playlists: [StreamedPlaylist] = [], starred: Set<String> = []) {
        self.songs = songs
        self.playlists = playlists
        self.starred = starred
    }
}

/// What a server lists for a song's file, which the stream that arrives is held against.
public struct StreamListing: Sendable, Equatable {
    public var size: Int64
    public var suffix: String?

    public init(size: Int64 = 0, suffix: String? = nil) {
        self.size = size
        self.suffix = suffix
    }
}

/// A provider whose own player makes the sound (`ProviderPlaybackMode.external`). No provider in the app is one yet; the
/// shape is here so that the verdict rule for it is written and tested before one arrives.
public protocol ExternalPlayer: AnyObject, Sendable {
    func play(songID: String) async throws
    func pause() async
    func resume() async
    func stop() async
    func seek(to seconds: TimeInterval) async
}

public protocol StreamingProvider: AnyObject, Sendable {
    /// The provider's id ("opensubsonic"): lower-case letters, digits and "-".
    var id: String { get }
    /// Which of the provider's accounts this one reads (a random id made when the account was added).
    var account: String { get }
    var capabilities: ProviderCapabilities { get }
    var playbackMode: ProviderPlaybackMode { get }
    var storagePolicy: ProviderStoragePolicy { get }

    /// Whether the account has a credential. Reads the Keychain, never the network.
    func session() async -> ProviderSession
    /// Checks what the listener typed with the server and, when it is accepted, keeps what is needed in the Keychain.
    /// `.typed` providers only.
    func signIn(_ request: ProviderSignIn) async throws -> ProviderSession
    /// Starts a sign-in on the service's own terms. Nothing is kept until it is finished. `.oauth` providers only.
    func beginSignIn(_ method: SignInMethod) async throws -> SignInChallenge
    /// Finishes the sign-in `challenge` began: waits until the service accepts the device code, or reads the sign-in page's
    /// answer. When the service accepts it, keeps what is needed in the Keychain. Cancelling the task gives the sign-in up.
    func finishSignIn(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> ProviderSession
    /// The best the account's sign-in lets the service send, when that is less than the descriptor's ceiling (a sign-in that
    /// is only sent CD quality); nil when it is not less. Reads the Keychain, never the network.
    func signInQualityLimit() async -> StreamQuality?
    /// Deletes the account's Keychain item. The account's songs stay in the library until the account is removed.
    func signOut() async
    /// The address and name last signed in with, for filling the sign-in fields again. Read from the Keychain item only.
    func rememberedSignIn() async -> (server: String, user: String)?

    func search(_ text: String, limit: Int) async throws -> [StreamedSong]
    /// The account's whole library. `progress` is told how many songs have been listed so far.
    func library(progress: @escaping @Sendable (Int) -> Void) async throws -> ProviderLibrary
    func tracks(of albumID: String) async throws -> [StreamedSong]
    /// The song's bytes, for the transient playback cache. Blocks while it asks the server: never called on the main thread.
    /// `.engine` providers only.
    func openStream(_ songID: String) throws -> any RemoteCacheReader
    /// The same, sending at best `ceiling` (the listener's choice; nil for a provider with nothing to choose). The core
    /// opens streams through this one; a provider that offers no choice need not implement it.
    func openStream(_ songID: String, ceiling: StreamQuality?) throws -> any RemoteCacheReader
    /// `.external` providers only.
    var externalPlayer: (any ExternalPlayer)? { get }

    func setStarred(_ starred: Bool, songID: String) async throws
    func reportPlayed(songID: String, at date: Date) async throws
    /// A cover's bytes.
    func artwork(_ coverArt: String) async throws -> Data
    /// When the server asked Vespertine to wait, until when; nil while requests flow.
    var waitingUntil: Date? { get }
    /// Stops everything in flight. Called when the provider's switch goes off, before the provider is let go.
    func stop()
}

public extension StreamingProvider {
    var externalPlayer: (any ExternalPlayer)? { nil }
    func beginSignIn(_ method: SignInMethod) async throws -> SignInChallenge { throw StreamingError.unsupported }
    func finishSignIn(_ challenge: SignInChallenge, _ answer: SignInAnswer) async throws -> ProviderSession { throw StreamingError.unsupported }
    func signInQualityLimit() async -> StreamQuality? { nil }
    func openStream(_ songID: String, ceiling: StreamQuality?) throws -> any RemoteCacheReader { try openStream(songID) }
    func rememberedSignIn() async -> (server: String, user: String)? { nil }
    func setStarred(_ starred: Bool, songID: String) async throws { throw StreamingError.unsupported }
    func reportPlayed(songID: String, at date: Date) async throws { throw StreamingError.unsupported }
    func stop() {}
}

/// What goes wrong with a provider, in words the listener reads.
public enum StreamingError: Error, LocalizedError, Equatable, Sendable {
    /// The provider's switch is off.
    case off
    /// No credential, or the server no longer accepts it.
    case signedOut
    /// The server asked to wait.
    case askedToWait(seconds: TimeInterval)
    /// An http address that is not on the listener's own network.
    case insecureAddress
    case badAddress
    /// The server's own words.
    case server(String)
    case status(Int)
    /// The system's reason.
    case notAnswering(String)
    case malformedAnswer
    /// The provider's terms don't allow keeping its audio.
    case keepingRefused
    /// The provider needs something this build was made without.
    case notAvailableInThisBuild
    case unsupported
    /// The code or page of a sign-in was not used in time.
    case signInExpired
    /// The listener, or the service, turned the sign-in down.
    case signInDeclined
    /// The service sent a stream that is encrypted (DRM), which is refused rather than worked around. `service` is its name.
    case protectedStream(service: String)
    /// The service sent only a preview (a short excerpt) where the whole song was asked for.
    case previewOnly(service: String)
    /// The service lists the song but won't stream it (not in this country, or withdrawn).
    case notStreamable(service: String)

    public var errorDescription: String? {
        switch self {
        case .off:
            String(localized: "This music server is turned off in Settings.", comment: "A streamed song was asked for while its provider's switch is off.")
        case .signedOut:
            String(localized: "The server didn’t accept the sign-in. Sign in again in Settings.", comment: "A music server (OpenSubsonic) refused the stored credential, or there is none.")
        case .askedToWait(let seconds):
            String(localized: "The server asked Vespertine to wait. It will try again in \(Self.wait(seconds)).", comment: "A music server answered “too many requests”. %@ is a duration such as “1 minute”.")
        case .insecureAddress:
            String(localized: "An http address is only allowed for a server on your own network. Use https for this one.", comment: "The listener typed an unencrypted address for a music server that is not on the local network.")
        case .badAddress:
            String(localized: "That isn’t a server address. It should look like https://music.example.", comment: "The listener typed something that is not a URL for a music server.")
        case .server(let message):
            String(localized: "The server said: \(message)", comment: "%@ is an error message from a music server, in the server's own words.")
        case .status(let code):
            String(localized: "The server answered with HTTP status \(String(code)).", comment: "A stream’s server answered with an error. %@ is the HTTP status code, such as 404.")
        case .notAnswering(let reason):
            String(localized: "The server didn’t answer: \(reason)", comment: "%@ is the system's reason, such as “Could not connect to the server.”")
        case .malformedAnswer:
            String(localized: "The server’s answer couldn’t be read. It may not be an OpenSubsonic server.", comment: "A music server answered with something that is not the OpenSubsonic API.")
        case .keepingRefused:
            String(localized: "This service doesn’t allow keeping its music on disk, so it is only streamed.", comment: "A streamed song can't be kept offline, copied or exported.")
        case .notAvailableInThisBuild:
            String(localized: "Not available in this build.", comment: "A streaming provider needs something this copy of the app was built without.")
        case .unsupported:
            String(localized: "The server can’t do that.", comment: "A music server lacks the feature that was asked for.")
        case .signInExpired:
            String(localized: "The sign-in wasn’t finished in time. Start it again.", comment: "A streaming service's sign-in code or page expired before the listener finished.")
        case .signInDeclined:
            String(localized: "The sign-in was turned down.", comment: "The listener or a streaming service declined a sign-in on the service's own page.")
        case .protectedStream(let service):
            String(localized: "\(service) sent a protected stream, which Vespertine can’t play.", comment: "A streaming service sent an encrypted (DRM) stream. %@ is the service's name, such as TIDAL.")
        case .previewOnly(let service):
            String(localized: "\(service) sent only a preview of this song.", comment: "A streaming service sent a short excerpt instead of the whole song. %@ is the service's name.")
        case .notStreamable(let service):
            String(localized: "\(service) doesn’t stream this song here.", comment: "A streaming service lists a song but won't stream it (not in this country, or withdrawn). %@ is the service's name.")
        }
    }

    /// A wait in words: "1 minute", "55 seconds".
    public static func wait(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 90 ? [.hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 1
        return formatter.string(from: max(1, seconds.rounded(.up))) ?? "\(Int(seconds)) s"
    }
}

/// What a service that sends tiers actually sent for one song: the tier, the codec, the depth and the rate, and how it
/// reached the engine. The signal path's first row says it ("From TIDAL · Max (24-bit/96 kHz, FLAC, rewrapped from DASH)").
public struct StreamDelivery: Sendable, Equatable {
    /// The service's name as its makers write it: never translated.
    public var service: String
    /// The tier that arrived.
    public var quality: StreamQuality
    /// The tier asked for first: the listener's ceiling, within what the sign-in allows. Above `quality` when the service
    /// refused it and a lower tier was played.
    public var asked: StreamQuality
    /// The codec's name for display ("FLAC", "AAC", "E-AC-3").
    public var codec: String
    public var bitDepth: Int?
    public var sampleRate: Int?
    /// Dolby Atmos (E-AC-3 JOC and the like).
    public var isAtmos: Bool
    /// A protected stream (FairPlay) that macOS's own player plays: Vespertine never sees its samples.
    public var protected: Bool = false
    /// A stereo stream of a song that has a Dolby Atmos mix on the service, and why the mix didn't play.
    public var atmosMix: AtmosMix? = nil
    /// FLAC that arrived in DASH segments and was rewrapped into a plain FLAC file, frame for frame.
    public var rewrapped: Bool

    /// Why a song's Dolby Atmos mix didn't play, and its stereo version did.
    public enum AtmosMix: Sendable, Equatable {
        /// The listener's Atmos switch is off.
        case off
        /// The service didn't send the mix in a form macOS's player takes.
        case notSent
        /// macOS's player couldn't play it (no licence, no stream).
        case couldNotPlay
        /// The output is a speaker group (several DACs played as one), and macOS's player renders to one device.
        case speakerGroup
    }
    /// The extension of the file the engine reads.
    public var fileExtension: String

    public init(service: String, quality: StreamQuality, asked: StreamQuality, codec: String, bitDepth: Int? = nil, sampleRate: Int? = nil,
                isAtmos: Bool = false, rewrapped: Bool = false, fileExtension: String) {
        self.service = service
        self.quality = quality
        self.asked = asked
        self.codec = codec
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
        self.isAtmos = isAtmos
        self.rewrapped = rewrapped
        self.fileExtension = fileExtension
    }

    /// The service refused the tier asked for, and a lower one played.
    public var steppedDown: Bool { quality < asked }

    /// The tier's name: "Max", "Lossless", "High".
    public static func name(_ quality: StreamQuality) -> String {
        switch quality {
        case .max: String(localized: "Max", comment: "A streaming service's best quality tier (hi-res lossless). Shown in Settings and the signal path.")
        case .lossless: String(localized: "Lossless", comment: "A streaming service's CD-quality tier (16-bit, 44.1 kHz lossless).")
        case .high: String(localized: "High", comment: "A streaming service's lossy tier (AAC at up to 320 kb/s).")
        }
    }

    /// "From TIDAL".
    public var title: String {
        String(localized: "From \(service)", comment: "First row of the signal path for a streamed song. %@ is the service's name, such as TIDAL.")
    }

    /// "Max (24-bit/96 kHz, FLAC, rewrapped from DASH)".
    public var summary: String {
        var parts: [String] = []
        if let bitDepth, let sampleRate {
            parts.append(String(localized: "\(String(bitDepth))-bit/\(SampleRate.format(Double(sampleRate))) kHz", comment: "Bit depth and sample rate of a stream, such as 24-bit/96 kHz."))
        } else if let sampleRate {
            parts.append(String(localized: "\(SampleRate.format(Double(sampleRate))) kHz", comment: "Sample rate of a stream, such as 48 kHz."))
        }
        parts.append(codec)
        if rewrapped {
            parts.append(String(localized: "rewrapped from DASH", comment: "Signal path: FLAC that arrived as MPEG-DASH segments was put back into a plain FLAC file, frames untouched."))
        }
        // A Dolby Atmos mix is its own thing, not one of the stereo tiers: "Dolby Atmos (48 kHz, E-AC-3)".
        if isAtmos {
            return String(localized: "Dolby Atmos (\(parts.joined(separator: ", ")))", comment: "Signal path: a Dolby Atmos stream; %@ is its sample rate and codec, such as “48 kHz, E-AC-3”.")
        }
        return "\(Self.name(quality)) (\(parts.joined(separator: ", ")))"
    }

    /// Why the tier is what it is, when that is worth a sentence; nil when the tier asked for arrived.
    public var note: String? {
        if protected {
            return String(localized: "Protected stream (FairPlay): macOS plays it, and Vespertine never sees the samples.", comment: "Signal path note: a Dolby Atmos stream protected by FairPlay that macOS’s own player plays.")
        }
        switch atmosMix {
        case .off:
            return String(localized: "This song has a Dolby Atmos mix on \(service). It plays in stereo here because Dolby Atmos is off in Settings.", comment: "Signal path note: the song’s Dolby Atmos mix is switched off by the listener. %@ is the service (TIDAL).")
        case .notSent:
            return String(localized: "\(service) didn’t send its Dolby Atmos mix, so the stereo version played.", comment: "Signal path note: the service didn’t send a song’s Dolby Atmos mix. %@ is the service (TIDAL).")
        case .couldNotPlay:
            return String(localized: "\(service)’s Dolby Atmos mix couldn’t play here, so the stereo version played.", comment: "Signal path note: macOS couldn’t play a song’s Dolby Atmos mix. %@ is the service (TIDAL).")
        case .speakerGroup:
            return String(localized: "This song has a Dolby Atmos mix on \(service). It plays in stereo here because macOS renders Dolby Atmos to one output, and this is a speaker group.", comment: "Signal path note: the output is a speaker group (several DACs played as one), where macOS can’t render a song’s Dolby Atmos mix. %@ is the service (TIDAL).")
        case nil:
            break
        }
        guard steppedDown else { return nil }
        let asked = Self.name(asked)
        return String(localized: "\(service) didn’t send \(asked) for this song, so a lower tier played.", comment: "Signal path note: a streaming service refused the quality tier asked for. First %@ is the service (TIDAL), second the tier (Max).")
    }
}

/// A stream that knows what its service sent (`StreamDelivery`).
public protocol DeliveredStream {
    var delivery: StreamDelivery { get }
}

/// The honest verdict for streamed songs.
public enum StreamVerdict {
    /// Whether a song from a provider may be called bit-perfect at all, before the engine's own check of its path: never
    /// when the provider's own player makes the sound, and never when the server sent something other than its file.
    public static func mayBeBitPerfect(mode: ProviderPlaybackMode, converted: Bool) -> Bool {
        mode == .engine && !converted
    }

    /// Whether the stream that arrived is something other than the file the server lists: another size, or another container.
    /// What can't be told (the server lists neither) is not called converted.
    public static func isConverted(listed: StreamListing, size: Int64, fileExtension: String) -> Bool {
        if listed.size > 0, size != listed.size { return true }
        if let suffix = listed.suffix, !suffix.isEmpty, family(suffix) != family(fileExtension) { return true }
        return false
    }

    /// The same for a service that sends tiers (TIDAL). The library lists such a song at the best tier the service has, and
    /// the stream is whatever tier the listener's ceiling asked for (or the one below it the service sent): a FLAC-listed song
    /// played at High arrives as AAC. That is the listener's choice or the service's tier, not a server converting its file,
    /// so it is shown as the tier it is (`StreamDelivery`), and the lossy tier is never bit-perfect by the engine's own rule
    /// for lossy sources. Converted only when what arrived is not what the service said it sent.
    public static func isConverted(listed: StreamListing, size: Int64, fileExtension: String, delivery: StreamDelivery?) -> Bool {
        guard let delivery else { return isConverted(listed: listed, size: size, fileExtension: fileExtension) }
        return family(fileExtension) != family(delivery.fileExtension)
    }

    /// Extensions that name one container read as one.
    static func family(_ fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "wave": "wav"
        case "aif", "aifc": "aiff"
        case "oga": "ogg"
        case "mp4", "m4b", "alac": "m4a"
        case let other: other
        }
    }
}
