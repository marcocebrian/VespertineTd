//
// Vespertine: a share that went offline because its server stopped answering is mounted again as soon as the server
// answers, also while Vespertine is in the background ("reconnects automatically when the server is reachable"), not
// only at the next ten-minute check. Asking costs a TCP connect, which wakes no disk.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Offline shares come back when their server does", .serialized) @MainActor
struct OfflineShareRetryTests {
    @Test("In the background, a share whose server stopped answering is mounted at the next health check once the server answers")
    func unreachableShareComesBackInBackground() async throws {
        let rig = try Rig()
        defer { removeScratch(rig.root) }
        rig.server.up = false

        #expect(await rig.shares.connect(rig.source) == false)
        #expect(rig.shares.status(of: rig.source) == .offline(NetworkShareError.unreachable(host: rig.share.host).localizedDescription))
        #expect(rig.server.mounts == 1)

        // Still down: the background check only asks the server, it doesn't try to mount.
        await rig.shares.healthTick(inUse: false)
        #expect(rig.server.mounts == 1, "no mount while the server doesn't answer")
        #expect(rig.server.probes >= 1, "the server is asked whether it answers")
        #expect(!rig.shares.status(of: rig.source).isConnected)

        // The server is back (a VPN's route returned, the NAS finished booting). A minute later, Vespertine still in the
        // background: connected, without waiting out the ten-minute idle interval.
        rig.server.up = true
        await rig.shares.healthTick(inUse: false, now: .now.addingTimeInterval(60))
        #expect(rig.shares.status(of: rig.source) == .connected)
        #expect(rig.server.mounts == 2)
    }

    @Test("In the background, a share offline for another reason (its server answers) keeps the ten-minute interval")
    func otherFailuresKeepIdleInterval() async throws {
        let rig = try Rig()
        defer { removeScratch(rig.root) }
        rig.server.up = true
        rig.server.failure = .folderNotFound("Hi-Res")

        #expect(await rig.shares.connect(rig.source) == false)
        #expect(rig.server.mounts == 1)

        // The server answers but the folder is still missing: mounting again every 45 s would only keep a NAS awake.
        await rig.shares.healthTick(inUse: false, now: .now.addingTimeInterval(60))
        #expect(rig.server.mounts == 1)

        // Ten minutes on, the full check tries it again.
        await rig.shares.healthTick(inUse: false, now: .now.addingTimeInterval(NetworkShareManager.idleCheckInterval + 1))
        #expect(rig.server.mounts == 2)
    }

    @Test("In front, every health check tries an offline share, as before")
    func inUseTriesEveryTime() async throws {
        let rig = try Rig()
        defer { removeScratch(rig.root) }
        rig.server.up = false
        #expect(await rig.shares.connect(rig.source) == false)
        rig.server.up = true
        await rig.shares.healthTick(inUse: true)
        #expect(rig.shares.status(of: rig.source) == .connected)
    }
}

@MainActor
private struct Rig {
    let root: URL
    let library: LibraryStore
    let shares: NetworkShareManager
    let source: LibrarySource
    let share: NetworkShare
    let server = FakeServer()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-offline-retry-\(UUID())")
        let mounted = root.appendingPathComponent("mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: mounted, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: root.appendingPathComponent("defaults.plist").path))
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        library = try LibraryStore(dataDirectory: root.appendingPathComponent("library"))
        source = try library.database.addSource(LibrarySource(path: "/Volumes/music", mode: .reference,
                                                              remoteURL: "smb://music@10.10.10.21/music"))
        share = try #require(source.networkShare)
        shares = NetworkShareManager(library: library, settings: settings, dataDirectory: root)
        let server = server
        shares.probe = { _, _ in server.probe() }
        shares.mounter = { share, _ in
            try server.mount(host: share.host)
            return mounted
        }
    }
}

nonisolated private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var isUp = false
    private var failWith: NetworkShareError?
    private var mountCount = 0
    private var probeCount = 0

    var up: Bool {
        get { lock.withLock { isUp } }
        set { lock.withLock { isUp = newValue } }
    }
    /// What mounting fails with while the server answers (nil: it mounts).
    var failure: NetworkShareError? {
        get { lock.withLock { failWith } }
        set { lock.withLock { failWith = newValue } }
    }
    var mounts: Int { lock.withLock { mountCount } }
    var probes: Int { lock.withLock { probeCount } }

    func probe() -> Bool { lock.withLock { probeCount += 1; return isUp } }

    func mount(host: String) throws {
        let (up, failure): (Bool, NetworkShareError?) = lock.withLock { mountCount += 1; return (isUp, failWith) }
        guard up else { throw NetworkShareError.unreachable(host: host) }
        if let failure { throw failure }
    }
}
