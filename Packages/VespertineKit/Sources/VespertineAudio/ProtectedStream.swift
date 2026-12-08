//
// Vespertine: songs only macOS's own player may play. A streaming service may send a song's Dolby Atmos mix only as a
// protected stream (HLS under FairPlay): its samples are decrypted, decoded and rendered inside macOS, the way Apple Music's
// are, and Vespertine never sees them. The engine asks before it opens a song whether its address names such a stream; the
// service that registered the address's scheme answers, and gets the key for macOS from its own licence server. Nothing of
// the protection is worked around: the keys never leave macOS's media stack.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFoundation
import Foundation

/// A song macOS's own player plays from a protected stream.
public protocol ProtectedStream: AnyObject, Sendable {
    /// The HLS playlist macOS's player opens.
    var playlist: URL { get }
    /// What the signal path says macOS renders.
    var rendering: SystemRendering { get }
    /// FairPlay: the application certificate the key request is made with.
    func certificate() async throws -> Data
    /// FairPlay: the content key answer (CKC) to a key request (SPC), from the service's licence server.
    func contentKey(for request: Data) async throws -> Data
    /// macOS couldn't play it (no licence, no stream): the song is played from its ordinary stream instead.
    func couldNotPlay(_ error: any Error)
}

/// Why an output can't take a protected stream, told to the song's service so its ordinary stream can say why it played.
public enum ProtectedStreamRefusal: Sendable, Equatable {
    /// Several DACs played as one output (a speaker group): macOS's player renders to one device, so there is no mix to give it.
    case speakerGroup
}

/// Who answers, for an address scheme, whether a song plays from a protected stream.
public enum ProtectedStreams {
    public typealias Opener = @Sendable (URL) throws -> (any ProtectedStream)?
    public typealias Declined = @Sendable (URL, ProtectedStreamRefusal) -> Void
    private static let openers = Locked([String: Opener]())
    private static let decliners = Locked([String: Declined]())

    /// `declined` is told when the output can't take the song's protected stream and its ordinary stream plays instead.
    public static func register(scheme: String, _ opener: @escaping Opener, declined: Declined? = nil) {
        openers.withLock { $0[scheme.lowercased()] = opener }
        decliners.withLock { $0[scheme.lowercased()] = declined }
    }

    public static func unregister(scheme: String) {
        openers.withLock { $0[scheme.lowercased()] = nil }
        decliners.withLock { $0[scheme.lowercased()] = nil }
    }

    /// The protected stream `url` plays from, if its scheme's service says it has one. Blocks while the service is asked.
    public static func open(_ url: URL) throws -> (any ProtectedStream)? {
        guard let scheme = url.scheme?.lowercased(), let opener = openers.withLock({ $0[scheme] }) else { return nil }
        return try opener(url)
    }

    /// Tells the song's service that this output can't take its protected stream, so nothing is asked for and the ordinary
    /// stream plays. Not blocking; a scheme nobody registered, or a file, is not told.
    public static func decline(_ url: URL, because reason: ProtectedStreamRefusal) {
        guard let scheme = url.scheme?.lowercased(), let declined = decliners.withLock({ $0[scheme] }) else { return }
        declined(url, reason)
    }
}

public enum FairPlay {
    /// The content id a key request is made for: the host of its `skd://` address (as TIDAL's own player takes it).
    public static func contentIdentifier(_ keyURI: String?) -> Data? {
        guard let keyURI, let url = URL(string: keyURI), url.scheme?.lowercased() == "skd", let host = url.host, !host.isEmpty else { return nil }
        return Data(host.utf8)
    }
}

/// What the engine asks of whichever of macOS's players is playing a song for it: the renderer it feeds (a Dolby Atmos file),
/// or the player of a protected stream.
protocol SystemPlayback: AnyObject, SystemRenderTap {
    var item: PlayableItem { get }
    var rendering: SystemRendering { get }
    var duration: TimeInterval { get }
    var position: TimeInterval { get }
    /// Played to its end.
    var finished: Bool { get }
    var failure: Error? { get }
    func prepare(at seconds: TimeInterval) throws
    func play()
    func pause()
    func stop()
    func setVolume(_ volume: Float)
}

extension SystemRendererSession: SystemPlayback {}

/// A protected stream played by macOS's own player, with the key from the stream's service. Vespertine sees no samples, so
/// there is nothing for the meters or the Visualizer, and the song is never bit-perfect.
final class ProtectedRendererSession: NSObject, SystemPlayback, AVContentKeySessionDelegate, @unchecked Sendable {
    /// How long a protected song may take to be ready (playlist, licence, first segments) before the ordinary stream plays.
    static let readyLimit: TimeInterval = 20

    let item: PlayableItem
    let rendering: SystemRendering
    private let stream: any ProtectedStream
    private let asset: AVURLAsset
    private let keys: AVContentKeySession
    private let playerItem: AVPlayerItem
    private let player: AVPlayer
    private let keyQueue = DispatchQueue(label: "org.szeremeta.vespertine.fairplay")
    private let state = NSLock()
    private var ended = false              // under `state`
    private var keyFailure: Error?          // under `state`
    private var playFailure: Error?         // under `state`
    private var stopped = false             // under `state`
    private var observers: [NSObjectProtocol] = []
    private(set) var duration: TimeInterval = 0

    init(item: PlayableItem, stream: any ProtectedStream, deviceUID: String?, spatial: Bool, volume: Float) {
        self.item = item
        self.stream = stream
        var rendering = stream.rendering
        rendering.spatial = spatial
        rendering.protected = true
        self.rendering = rendering
        asset = AVURLAsset(url: stream.playlist)
        keys = AVContentKeySession(keySystem: .fairPlayStreaming)
        playerItem = AVPlayerItem(asset: asset)
        playerItem.allowedAudioSpatializationFormats = spatial ? .monoStereoAndMultichannel : []
        player = AVPlayer(playerItem: playerItem)
        player.audioOutputDeviceUniqueID = deviceUID
        player.volume = volume
        player.actionAtItemEnd = .pause
        super.init()
        keys.setDelegate(self, queue: keyQueue)
        keys.addContentKeyRecipient(asset)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.state.lock(); self.ended = true; self.state.unlock()
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: nil) { [weak self] notice in
            guard let self else { return }
            let error = notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? SourceOpenerError.unsupported(self.stream.playlist)
            self.state.lock(); self.playFailure = error; self.state.unlock()
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        stop()
    }

    // MARK: The key

    func contentKeySession(_ session: AVContentKeySession, didProvide keyRequest: AVContentKeyRequest) {
        answer(keyRequest)
    }

    func contentKeySession(_ session: AVContentKeySession, didProvideRenewingContentKeyRequest keyRequest: AVContentKeyRequest) {
        answer(keyRequest)
    }

    func contentKeySession(_ session: AVContentKeySession, contentKeyRequest keyRequest: AVContentKeyRequest, didFailWithError err: Error) {
        state.lock(); keyFailure = err; state.unlock()
        log.error("The protected stream's key request failed: \(err.localizedDescription, privacy: .public)")
    }

    /// Makes the key request with the service's certificate, has the service's licence server answer it, and hands the answer
    /// to macOS. Nothing of either is kept.
    private func answer(_ request: AVContentKeyRequest) {
        let stream = stream
        Task { [weak self] in
            do {
                guard let id = FairPlay.contentIdentifier(request.identifier as? String) else { throw SourceOpenerError.unsupported(stream.playlist) }
                let certificate = try await stream.certificate()
                let spc: Data = try await withCheckedThrowingContinuation { done in
                    request.makeStreamingContentKeyRequestData(forApp: certificate, contentIdentifier: id, options: nil) { data, error in
                        if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? SourceOpenerError.unsupported(stream.playlist)) }
                    }
                }
                let ckc = try await stream.contentKey(for: spc)
                request.processContentKeyResponse(AVContentKeyResponse(fairPlayStreamingKeyResponseData: ckc))
            } catch {
                self?.keyFailed(error)
                request.processContentKeyResponseError(error)
            }
        }
    }

    private func keyFailed(_ error: Error) {
        state.lock(); keyFailure = error; state.unlock()
    }

    // MARK: Playing

    /// Waits (on the engine's thread) until macOS's player is ready, the licence granted and the first segments in, then puts
    /// it at `seconds`, paused. Throws when it isn't ready in time or fails: the engine then plays the ordinary stream.
    func prepare(at seconds: TimeInterval) throws {
        player.rate = 0
        let deadline = Date().addingTimeInterval(Self.readyLimit)
        while playerItem.status == .unknown, Date() < deadline {
            state.lock(); let failed = keyFailure ?? playFailure; let stopped = stopped; state.unlock()
            if let failed { throw failed }
            if stopped { throw CancellationError() }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard playerItem.status == .readyToPlay else {
            state.lock(); let failed = keyFailure ?? playFailure; state.unlock()
            throw playerItem.error ?? failed ?? SourceOpenerError.unsupported(stream.playlist)
        }
        let length = CMTimeGetSeconds(playerItem.duration)
        duration = length.isFinite && length > 0 ? length : 0
        guard seconds > 0 else { return }
        let target = CMTime(seconds: min(seconds, max(0, duration - 0.5)), preferredTimescale: 48_000)
        let sought = DispatchSemaphore(value: 0)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in sought.signal() }
        _ = sought.wait(timeout: .now() + 10)
    }

    func play() { player.rate = 1 }
    func pause() { player.rate = 0 }
    func setVolume(_ volume: Float) { player.volume = volume }

    func stop() {
        state.lock(); let was = stopped; stopped = true; state.unlock()
        guard !was else { return }
        player.rate = 0
        player.replaceCurrentItem(with: nil)
        keys.removeContentKeyRecipient(asset)
    }

    var position: TimeInterval {
        let now = CMTimeGetSeconds(player.currentTime())
        return now.isFinite ? max(0, duration > 0 ? min(now, duration) : now) : 0
    }

    var finished: Bool { state.lock(); defer { state.unlock() }; return ended }

    var failure: Error? {
        state.lock(); let failed = playFailure ?? keyFailure; state.unlock()
        if let failed { return failed }
        return playerItem.status == .failed ? (playerItem.error ?? SourceOpenerError.unsupported(stream.playlist)) : nil
    }

    // MARK: Visualizer: nothing (the samples never reach Vespertine)

    func setTapping(_ on: Bool) {}
    func setMetering(_ on: Bool) {}
    func takeChannelPeaks() -> [Float]? { nil }
    var channelLabels: [AudioChannelLabel]? { nil }
    func copy(left: inout [Float], right: inout [Float]) -> PlaybackEngine.VisualizerTapRead? { nil }
}
