import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

/// The phone is told which songs the Mac streams (from a music server or TIDAL), so it marks them "Plays on the Mac" and
/// doesn't try to play them itself. The iOS app gets a name only: no TIDAL code goes into it.
@Suite("Remote: songs that play on the Mac only")
struct RemoteMacOnlyTests {
    @Test("A streamed song names where it streams from; a file names nothing")
    func streamedSongsAreMarked() {
        let location = StreamLocation.location(provider: "tidal", account: "a1", id: "9990101")
        let streamed = Track.transient(location: location, title: "Lantern Theme")
        #expect(streamed.isStreamed)
        #expect(RemoteBridge.macOnly(streamed, server: "TIDAL") == "TIDAL")
        #expect(RemoteBridge.macOnly(streamed, server: nil) == "tidal", "no account name: the provider's id")
        let file = Track.transient(location: "file:///Music/a.flac", title: "A File")
        #expect(RemoteBridge.macOnly(file, server: "TIDAL") == nil)
    }
}
