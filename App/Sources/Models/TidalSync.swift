//
// Vespertine (this fork): writes to TIDAL made in Vespertine. Edits of a TIDAL playlist (add, remove, reorder, rename, delete),
// a new TIDAL playlist, and hearts that couldn't be sent at once wait in the library's queue (they survive a quit and a
// sign-out), go to TIDAL in order as soon as it can be reached, and the account is pulled again once nothing waits, so a pull
// never undoes a write not sent yet. While TIDAL is off, nothing is routed: every playlist is the listener's own.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Observation
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

@MainActor
@Observable
final class TidalSyncModel: TidalPlaylistRouter {
    let queue: TidalSyncQueue
    /// Writes waiting to be sent.
    private(set) var pending = 0
    /// Why the queue waits (offline, TIDAL asked to wait, signed out), while it does.
    private(set) var waiting: String?
    /// The last thing worth saying about a write: skipped, refused, a song not on TIDAL, a TIDAL version added.
    private(set) var notice: String?
    /// Library playlists being created on TIDAL (their creation not sent yet): edits to them go to TIDAL too.
    private(set) var pendingCreates: Set<Int64> = []

    @ObservationIgnored private let database: LibraryDatabase
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var drainTask: Task<Void, Never>?

    init(database: LibraryDatabase) {
        self.database = database
        queue = TidalSyncQueue(database: database)
        countPending()
    }

    /// Called once the app model is made: follows TIDAL's switch and account from then on.
    func start(_ model: AppModel) {
        self.model = model
        model.streaming.tidalSync = self
        watch()
    }

    private func watch() {
        withObservationTracking { attach() } onChange: {
            Task { @MainActor [weak self] in self?.watch() }
        }
    }

    private func attach() {
        guard let model else { return }
        let on = model.streaming.isOn(Tidal.providerID)
        model.library.tidalRouter = on ? self : nil
        let found = on ? model.streaming.tidalAccount() : nil
        let account = found?.source.streamedAccount?.account
        let writer = found.map { TidalWriter(provider: $0.provider) }
        let changed = account != self.account
        self.account = account
        let queue = queue
        Task {
            await queue.use(writer, account: account)
            if writer != nil, changed { self.drainSoon() }
        }
    }

    var isAvailable: Bool { model?.streaming.tidalShown == true }

    // MARK: Queue

    func enqueue(_ ops: [TidalOp]) {
        for op in ops { try? TidalSyncQueue.enqueue(op, in: database) }
        countPending()
        drainSoon()
    }

    private func countPending() {
        let ops = TidalSyncQueue.pending(in: database)
        pending = ops.count
        pendingCreates = Set(ops.compactMap { if case .createPlaylist(let id, _, _) = $0 { id } else { nil } })
    }

    /// Sends what waits a moment from now (a drag of several songs is one run), then pulls the account if something was sent.
    func drainSoon() {
        drainTask?.cancel()
        drainTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let report = await self.send()
            if report.sent > 0, self.pending == 0, let source = self.model?.streaming.tidalAccount()?.source {
                self.model?.streaming.sync(source)
            }
        }
    }

    /// Sends what waits, and says how it went.
    @discardableResult
    private func send() async -> TidalSyncQueue.DrainReport {
        let report = await queue.drain()
        countPending()
        waiting = report.stopped && pending > 0 ? (report.error ?? Self.waitingWords(pending)) : nil
        if let skipped = report.skipped.last { notice = skipped }
        if report.sent > 0 || report.dropped > 0 { model?.library.bumpRevision() }
        return report
    }

    /// Before TIDAL's library is pulled: what waits is sent first. Answers why the pull must wait, when writes are left.
    func beforePull(_ provider: String) async -> String? {
        guard provider == Tidal.providerID, pending > 0 else { return nil }
        await send()
        return pending > 0 ? (waiting ?? Self.waitingWords(pending)) : nil
    }

    static func waitingWords(_ count: Int) -> String {
        String(localized: "\(count) changes wait to be sent to TIDAL.", comment: "TIDAL sync: writes made in Vespertine not sent yet.")
    }

    // MARK: Hearts

    /// A heart upstream's streaming core couldn't send now (offline, TIDAL asked to wait, signed out): it waits in the queue.
    /// One TIDAL refused for good is not kept.
    func favoriteNotSent(_ track: Track, favorite: Bool, error: any Error) {
        guard let ref = track.streamRef, ref.provider == Tidal.providerID else { return }
        if let refusal = error as? TidalRefusal, (400..<500).contains(refusal.status), refusal.status != 429,
           refusal.asStreamingError != .signedOut { return }
        enqueue([.favorite(kind: .track, id: ref.id, on: favorite)])
    }

    // MARK: Playlists (the library's router)

    func isTidalPlaylist(_ id: Int64) -> Bool {
        guard let model, model.streaming.isOn(Tidal.providerID) else { return false }
        return model.streaming.tidalPlaylists.contains(id) || pendingCreates.contains(id)
    }

    /// Sidebar › + › New TIDAL Playlist: a playlist here at once, made on TIDAL by the queue.
    func newPlaylist(name: String) -> Playlist? {
        guard let model, isAvailable, let playlist = model.library.createPlaylist(name: name), let id = playlist.id else { return nil }
        enqueue([.createPlaylist(localId: id, title: name, description: "")])
        return playlist
    }

    /// The TIDAL id of a library row: its own, or its TIDAL copy's (a file linked to a TIDAL song).
    private func tidalID(_ track: Track) -> (id: String, row: Int64)? {
        if let ref = track.streamRef, ref.provider == Tidal.providerID, let row = track.id { return (ref.id, row) }
        if let partner = model?.library.copyPartner(of: track), let ref = partner.streamRef, ref.provider == Tidal.providerID, let row = partner.id {
            return (ref.id, row)
        }
        return nil
    }

    func append(_ trackIDs: [Int64], to playlist: Int64) {
        guard let model else { return }
        let library = model.library
        let byID = Dictionary(library.tracks(ids: trackIDs).compactMap { t in t.id.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        let tracks = trackIDs.compactMap { byID[$0] }
        let found = tracks.map { tidalID($0) }
        let plan = TidalRouting.additions(zip(tracks, found).compactMap { track, hit in track.id.map { ($0, hit?.id) } })
        let rows = found.compactMap { $0?.row }
        if !rows.isEmpty {
            try? library.database.append(trackIDs: rows, to: playlist)
            enqueue([.add(playlist: playlist, trackIds: plan.tidal)])
        }
        // Local songs with no TIDAL copy: their TIDAL version by ISRC, added in their place; refused when there is none.
        let local = plan.needsLookup.compactMap { byID[$0] }
        guard !local.isEmpty else { library.bumpRevision(); return }
        guard let (source, provider) = model.streaming.tidalAccount(), let account = source.streamedAccount?.account else {
            notice = Self.notOnTidal
            return
        }
        let writer = TidalWriter(provider: provider)
        Task {
            for track in local {
                guard let song = try? await writer.song(forISRC: track.isrc),
                      let row = (try? library.database.addStreamedSongs([song], provider: Tidal.providerID, account: account))?[song.id] else {
                    notice = Self.notOnTidal
                    continue
                }
                try? library.database.append(trackIDs: [row], to: playlist)
                enqueue([.add(playlist: playlist, trackIds: [song.id])])
                notice = Self.addedTidalVersion(track.title)
            }
            library.bumpRevision()
        }
    }

    func reordered(_ playlist: Int64, from old: [String], to new: [String]) {
        let ops: [TidalOp] = TidalRouting.edits(from: old, to: new).map { edit in
            switch edit {
            case .remove(let trackId, let index): .remove(playlist: playlist, trackId: trackId, index: index)
            case .move(let from, let to): .move(playlist: playlist, from: from, to: to)
            }
        }
        if !ops.isEmpty { enqueue(ops) }
    }

    func renamed(_ playlist: Int64, to name: String) {
        enqueue([.edit(playlist: playlist, title: name, description: "")])
    }

    func deleted(uuid: String) {
        enqueue([.delete(uuid: uuid)])
    }

    /// A sentence for Settings › TIDAL's status (Track Radio that couldn't start, say).
    func say(_ sentence: String) { notice = sentence }

    static var notOnTidal: String {
        String(localized: "Not on TIDAL", comment: "A local song added to a TIDAL playlist has no TIDAL version (or no ISRC to find it by).")
    }

    static func addedTidalVersion(_ title: String) -> String {
        String(localized: "Added the TIDAL version of “\(title)”", comment: "A local song added to a TIDAL playlist was matched to TIDAL's version of it.")
    }
}
