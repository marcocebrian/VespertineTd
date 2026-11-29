//
// Vespertine Remote: what the connection banner says. The Mac, each share and each folder may each have something to
// say at once; the banner above the screens shows one of them in a line, and the rest behind a tap.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import VespertineRemoteClient
import VespertineShare

/// One thing the banner can say about the Mac, a share or a folder: a short line for the banner, and the whole wording
/// for the details and for VoiceOver.
struct ConnectionNotice: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The demo's bar.
        case demo
        /// Connecting to the Mac, or the Mac stopped answering moments ago: a calm line.
        case connecting, waiting
        /// The Mac can't be reached, and why as far as this device can tell. Vespertine keeps trying meanwhile.
        case mac(ReachTrouble)
        /// The Mac no longer knows this device.
        case unpaired
        /// This app and the Mac's don't speak the same version.
        case incompatible
        /// A share or a folder can't be used. `unreachable`: a share's server doesn't answer at its address.
        case trouble(folder: Bool, unreachable: Bool)
        /// A share is being read for the first time.
        case firstScan
    }

    let kind: Kind
    /// The Mac's, the share's or the folder's ID.
    let id: String
    /// What the banner says, in one short line.
    let line: String
    /// The whole wording: what the details show, and what VoiceOver reads.
    let words: String

    /// A spinner goes beside it: something is under way (connecting, trying again, reading).
    var busy: Bool {
        switch kind {
        case .connecting, .waiting, .mac, .firstScan: true
        case .demo, .unpaired, .incompatible, .trouble: false
        }
    }

    /// Which one the banner shows when there are several: the lowest. The device being offline explains everything else;
    /// then what only a person can fix; then the Mac, which the remote is for, ahead of a share; calm lines and news last.
    var rank: Int {
        switch kind {
        case .mac(.offline): 0
        case .unpaired, .incompatible: 1
        case .trouble(folder: true, _): 2
        case .mac: 3
        case .trouble(folder: false, _): 4
        case .connecting, .waiting: 5
        case .firstScan: 6
        case .demo: 7
        }
    }

    /// While this device plays a song that doesn't need this share or folder (it comes from somewhere else, or a copy
    /// is kept here), its trouble isn't said at all: the music plays, and Sources still shows it.
    func waits(for song: SongHere?) -> Bool {
        guard case .trouble = kind, let song else { return false }
        return song.kept || (song.source != nil && song.source != id)
    }
}

/// The song loaded in this device's own player, as far as the banner cares.
struct SongHere: Equatable {
    /// The ID of the Mac, share or folder it comes from; nil when that can't be told.
    var source: String?
    /// A copy of it is kept on this device: it plays with its source away.
    var kept: Bool
}

extension ConnectionNotice {
    /// The Mac isn't connected: connecting, waiting a moment, or why it can't be reached.
    static func reaching(_ reaching: ConnectionBanner.ReachingLine, trouble: ReachTrouble, mac id: String, name: String) -> ConnectionNotice {
        switch reaching {
        case .connecting:
            let words = String(localized: "Connecting to “\(name)”…")
            return .init(kind: .connecting, id: id, line: words, words: words)
        case .waiting:
            let words = String(localized: "Waiting for “\(name)”…", comment: "Connection banner on the iPhone for the first seconds after the Mac stops answering (it may just be restarting). %@ is the Mac's name.")
            return .init(kind: .waiting, id: id, line: words, words: words)
        case .trouble:
            return .init(kind: .mac(trouble), id: id, line: line(trouble), words: ConnectionBanner.words(trouble, mac: name))
        }
    }

    /// The banner's line for a Mac that can't be reached; the whole reason is in `ConnectionBanner.words`.
    static func line(_ trouble: ReachTrouble) -> String {
        switch trouble {
        case .offline:
            String(localized: "This device is offline", comment: "One-line connection banner on the iPhone: the device has no network. A tap shows the whole explanation.")
        case .notOnThisNetwork, .tailscaleOff:
            String(localized: "Mac not on this network", comment: "One-line connection banner on the iPhone: the paired Mac can't be found on this network. A tap shows the whole explanation.")
        case .notAnswering:
            String(localized: "Mac not answering · Retrying", comment: "One-line connection banner on the iPhone: the paired Mac doesn't answer and the app keeps trying. A tap shows the whole explanation.")
        }
    }

    static func unpaired(mac id: String, name: String) -> ConnectionNotice {
        .init(kind: .unpaired, id: id,
              line: String(localized: "Mac needs pairing again", comment: "One-line connection banner on the iPhone: the Mac no longer knows this device. Next to the button “Pair Again”."),
              words: String(localized: "“\(name)” no longer knows this device. Pair it again from the Mac’s Settings › Remote."))
    }

    static func incompatible(mac id: String) -> ConnectionNotice {
        .init(kind: .incompatible, id: id,
              line: String(localized: "Versions don’t match", comment: "One-line connection banner on the iPhone: this app's version and the Mac app's don't work together. A tap shows the whole explanation."),
              words: String(localized: "This version of Vespertine on this device doesn’t match Vespertine on the Mac. Update both to the latest version."))
    }

    static func demo(words: String) -> ConnectionNotice {
        .init(kind: .demo, id: DemoMac.serverID, line: words, words: words)
    }

    /// What a share or a folder has to say: why it can't be used, or its first scan; nil for nothing.
    static func source(id: String, name: String, status: ShareStatus) -> ConnectionNotice? {
        if let failure = status.failure, let words = status.trouble {
            let line: String
            if status.folder {
                line = String(localized: "Folder can’t be opened", comment: "One-line banner on the iPhone or iPad: a folder of music chosen in Files can't be opened. A tap shows why and what to do.")
            } else if failure == .unreachable {
                line = String(localized: "Server unreachable", comment: "One-line banner on the iPhone or iPad: an SMB share's server doesn't answer. A tap shows the whole explanation.")
            } else {
                line = words
            }
            return .init(kind: .trouble(folder: status.folder, unreachable: failure == .unreachable), id: id, line: line, words: words)
        }
        if status.scanned == nil, case .scanning(let songs) = status.scan {
            return .init(kind: .firstScan, id: id,
                         line: String(localized: "Reading “\(name)” · \(songs.formatted())", comment: "One-line banner on the iPhone while an SMB share is scanned for the first time. The first %@ is the share's name, the second a count of songs found so far that goes up."),
                         words: String(localized: "Reading “\(name)” for the first time. Songs found so far: \(songs.formatted())", comment: "Banner on the iPhone while an SMB share is scanned for the first time. The first %@ is the share's name, the second a count of songs that goes up."))
        }
        return nil
    }
}

enum ConnectionBanners {
    /// A banner above the screens: the notice it shows, and the others behind a tap, most important first.
    struct Banner: Equatable {
        let notice: ConnectionNotice
        let others: [ConnectionNotice]
    }

    /// The banners above the screens, top to bottom, for what the Mac, the shares and the folders have to say: never more
    /// than one. The Mac, a share and a folder each had their own, each several lines long with its own Sources button,
    /// and together they took the top third of the screen (TestFlight 1.0 (12)). The one that matters most shows; the
    /// others are behind a tap. A share or folder the song playing here doesn't need says nothing at all.
    static func shown(_ notices: [ConnectionNotice], songHere: SongHere?) -> [Banner] {
        let ranked = notices.filter { !$0.waits(for: songHere) }
            .enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
        guard let first = ranked.first else { return [] }
        return [Banner(notice: first, others: Array(ranked.dropFirst()))]
    }
}
