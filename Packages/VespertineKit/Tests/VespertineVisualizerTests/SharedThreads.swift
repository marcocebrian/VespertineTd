//
// Vespertine: for tests of what the system's texture loader does: it works on the threads Swift's tasks share, so a test
// that waits for it must not wait on one of them, and a test can take all of them to see a cover come anyway.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

enum SharedThreads {
    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// `body`'s result, worked out on a thread of its own, never one of Swift's shared threads: the texture loader needs
    /// one of those free, and a test waiting for it on one takes from it what it waits for (a three-core runner has three).
    static func off<T>(_ body: @escaping () throws -> T) async throws -> T {
        let work = Box(body)
        let out = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Box<T>, Error>) in
            let thread = Thread {
                do { continuation.resume(returning: Box(try work.value())) } catch { continuation.resume(throwing: error) }
            }
            thread.name = "Test, off Swift's shared threads"
            thread.start()
        }
        return out.value
    }

    /// `body` run on this thread (which must not be one of the shared threads) while every one of Swift's shared threads
    /// is taken, as on a busy Mac or a three-core runner whose other tests are all waiting. They are let go when `body`
    /// returns, or after `limit` seconds whatever happens (so a `body` that waits on them ends then, and says so by how
    /// long it took).
    static func taken<T>(upTo limit: Double = 10, _ body: () throws -> T) rethrows -> T {
        let width = ProcessInfo.processInfo.activeProcessorCount
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let holders = 2 * width
        for _ in 0..<holders {
            Task.detached { started.signal(); hold(release, limit) }
        }
        // As many as there are cores is the whole pool; others' tasks may already hold some, so not all may start.
        let deadline = DispatchTime.now() + 5
        for _ in 0..<width where started.wait(timeout: deadline) == .timedOut { break }
        defer { for _ in 0..<holders { release.signal() } }
        return try body()
    }

    private static func hold(_ release: DispatchSemaphore, _ limit: Double) {
        _ = release.wait(timeout: .now() + limit)
    }
}
