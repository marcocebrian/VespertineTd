//
// Vespertine: the system's texture loader, asked so that no caller waits on it for long. It does its work on the
// threads Swift's tasks share, for its synchronous call and its asynchronous one alike: while every one of those is
// busy (as many covers or other waits at once as the Mac has cores: three on a small Mac or a CI runner), it answers
// nothing at all until one is free. So it is only ever asked through its asynchronous call, waited for at most
// `timeout`, and once it has missed that it isn't asked again until its late answer has come: meanwhile each picture is
// uploaded by hand, so a stalled loader costs one wait, not one a cover.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreGraphics
import Foundation
import Metal
import MetalKit

final class SystemTextureLoader: @unchecked Sendable {
    /// The one the album stage's covers and the visualizer's cover go through.
    static let shared = SystemTextureLoader()

    /// Asks the loader for a texture of a picture; `answer` is called once, on any thread, whenever it answers.
    typealias Ask = (_ image: CGImage, _ options: [MTKTextureLoader.Option: Any], _ device: MTLDevice,
                     _ answer: @escaping @Sendable (MTLTexture?, Error?) -> Void) -> Void

    /// The system's texture loader, through its asynchronous call (never its synchronous one, which blocks its caller
    /// for as long as the shared threads are busy, for good if the caller is one of them).
    static func system(_ image: CGImage, _ options: [MTKTextureLoader.Option: Any], _ device: MTLDevice,
                       _ answer: @escaping @Sendable (MTLTexture?, Error?) -> Void) {
        MTKTextureLoader(device: device).newTexture(cgImage: image, options: options) { texture, error in answer(texture, error) }
    }

    /// How long one picture is waited for. The loader takes a few milliseconds when one of the shared threads is free;
    /// 2 s missed means none has been for that long, and waiting longer would only keep the cover a placeholder (the
    /// picture uploaded by hand is the same picture).
    let timeout: DispatchTimeInterval
    private let ask: Ask
    private let lock = NSLock()
    /// Requests that missed their time and haven't been answered yet.
    private var late = 0

    init(timeout: DispatchTimeInterval = .seconds(2), ask: @escaping Ask = SystemTextureLoader.system) {
        self.timeout = timeout
        self.ask = ask
    }

    /// Whether a request missed its time and the loader hasn't answered it yet (it isn't asked again meanwhile).
    var isStalled: Bool { lock.withLock { late > 0 } }

    /// The loader didn't answer in time, or hasn't yet answered one that didn't.
    struct Stalled: Error {}

    /// It answered without a texture or an error.
    struct NoAnswer: Error {}

    private final class Request: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var texture: MTLTexture?
        var error: Error?
        var answered = false
        var abandoned = false
    }

    /// A texture of `image` made by the loader with `options`. Throws `Stalled` when the loader doesn't answer within
    /// `timeout` (the caller is free again by then), or at once while it still owes a late answer; else the loader's error.
    func texture(_ image: CGImage, options: [MTKTextureLoader.Option: Any], device: MTLDevice) throws -> MTLTexture {
        if isStalled { throw Stalled() }
        let request = Request()
        ask(image, options, device) { [self] texture, error in
            lock.withLock {
                guard !request.answered else { return }
                request.answered = true
                request.texture = texture
                request.error = error
                if request.abandoned { late -= 1 }
            }
            request.done.signal()
        }
        if request.done.wait(timeout: .now() + timeout) == .timedOut {
            let missed = lock.withLock { () -> Bool in
                guard !request.answered else { return false }   // it answered just as the wait ended
                request.abandoned = true
                late += 1
                return true
            }
            if missed { throw Stalled() }
        }
        let (texture, error) = lock.withLock { (request.texture, request.error) }
        if let texture { return texture }
        throw error ?? NoAnswer()
    }

    /// `texture(_:options:device:)` as the covers ask for textures.
    func loading(device: MTLDevice) -> AlbumStageCover.TextureLoading {
        { image, options in try self.texture(image, options: options, device: device) }
    }
}
