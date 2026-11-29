//
// Vespertine: the connection banner: the Mac, the shares and the folders say what is wrong in one banner, one line long.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertineRemoteClient
import VespertineShare
@testable import VespertineRemote

@MainActor
@Suite struct OneConnectionBanner {
    let macName = "Alexander’s MacBook Pro"
    var macNotAnswering: ConnectionNotice { .reaching(.trouble, trouble: .notAnswering, mac: "mac-1", name: macName) }

    func share(_ id: String = "share-nas", reachable: Bool? = false) -> ConnectionNotice? {
        var status = ShareStatus()
        status.reachable = reachable
        return .source(id: id, name: "Music", status: status)
    }

    @Test func theMacNotAnsweringAndAServerThatCantBeReachedAreOneBanner() throws {
        // TestFlight 1.0 (12): both said so at once, in two banners of three lines each with a Sources button apiece.
        let server = try #require(share())
        let shown = ConnectionBanners.shown([macNotAnswering, server], songHere: nil)
        #expect(shown.count == 1)
        #expect(shown.first?.notice == macNotAnswering)
        #expect(shown.first?.others == [server])
    }

    @Test func whichOneShowsDoesNotDependOnTheOrderTheyCameIn() throws {
        let server = try #require(share())
        let shown = ConnectionBanners.shown([server, macNotAnswering], songHere: nil)
        #expect(shown.map(\.notice) == [macNotAnswering])
        #expect(shown.first?.others == [server])
    }

    @Test func manySourcesInTroubleAreStillOneBanner() throws {
        let one = try #require(share("share-a"))
        let two = try #require(share("share-b"))
        var folderStatus = ShareStatus()
        folderStatus.folder = true
        folderStatus.scan = .failed(.notFound)
        let folder = try #require(ConnectionNotice.source(id: "share-folder-x", name: "Drive", status: folderStatus))
        let shown = ConnectionBanners.shown([one, macNotAnswering, two, folder], songHere: nil)
        #expect(shown.count == 1)
        // A folder that needs choosing again is something only a person can fix: it comes first.
        #expect(shown.first?.notice == folder)
        #expect(shown.first?.others == [macNotAnswering, one, two])
    }

    @Test func thisDeviceBeingOfflineIsWhatTheBannerSays() throws {
        let offline = ConnectionNotice.reaching(.trouble, trouble: .offline, mac: "mac-1", name: macName)
        let server = try #require(share())
        #expect(ConnectionBanners.shown([server, offline], songHere: nil).map(\.notice) == [offline])
    }

    @Test func aCalmLineGivesWayToATrouble() throws {
        let connecting = ConnectionNotice.reaching(.connecting, trouble: .notAnswering, mac: "mac-1", name: macName)
        let server = try #require(share())
        #expect(ConnectionBanners.shown([connecting, server], songHere: nil).map(\.notice) == [server])
    }

    @Test func aServerNothingPlayingNeedsIsNotMentioned() throws {
        let server = try #require(share())
        // This device plays a song from the Mac, or one kept here: the share isn't needed, and isn't mentioned at all.
        let fromTheMac = ConnectionBanners.shown([macNotAnswering, server], songHere: SongHere(source: "mac-1", kept: false))
        #expect(fromTheMac.map(\.notice) == [macNotAnswering])
        #expect(fromTheMac.first?.others == [])
        #expect(ConnectionBanners.shown([server], songHere: SongHere(source: "share-nas", kept: true)).isEmpty)
        // A song from that share, not kept here, needs it.
        #expect(ConnectionBanners.shown([server], songHere: SongHere(source: "share-nas", kept: false)).map(\.notice) == [server])
        // Where the song comes from can't be told: said, to be safe.
        #expect(ConnectionBanners.shown([server], songHere: SongHere(source: nil, kept: false)).count == 1)
    }

    @Test func nothingToSayIsNoBanner() {
        #expect(ConnectionBanners.shown([], songHere: nil).isEmpty)
        #expect(share(reachable: true) == nil)
    }

    @Test func theLineIsShortAndTheWholeWordingIsKeptForTheDetails() throws {
        let server = try #require(share())
        #expect(macNotAnswering.words == ConnectionBanner.words(.notAnswering, mac: macName))
        #expect(server.words == ShareWording.trouble(.unreachable))
        for notice in [macNotAnswering, server] {
            #expect(!notice.line.contains("\n"))
            #expect(notice.line.count * 2 < notice.words.count)
        }
        // Every reason the Mac can't be reached has a line, and each is short.
        for trouble in [ReachTrouble.offline, .notOnThisNetwork, .tailscaleOff, .notAnswering] {
            #expect(ConnectionNotice.line(trouble).count <= 32)
        }
    }
}
