// Run serially, on an explicitly selected simulator. No network or real pairing required.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
import XCTest

/// The Lyrics view: the Mac's Lyrics window on the phone. It opens from Now Playing for a song with lyrics, a tap on a synced
/// line plays from it, plain lyrics and a song without any show too, and it closes back to Now Playing.
@MainActor
final class LyricsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testLyricsOpenFromNowPlayingPlayFromALineAndClose() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "The phone's tab layout.")
        // The demo's pretend Mac plays (nothing makes a sound); its first song has synced lyrics and is paused 74 s in.
        app.launchArguments = ["-VTDemo", "YES", "-VTScreen", "nowPlaying", "-VTVinyl", "NO", "-playsOnThisDevice", "NO"]
        app.launch()

        let button = app.buttons["lyrics-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "a song with lyrics has the Lyrics button")
        button.tap()

        let first = app.buttons["lyrics-line-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.label, "Lanterns on the water, one by one")
        XCTAssertFalse(first.isSelected, "74 s in, the first line has been sung")
        XCTAssertTrue(app.buttons["lyrics-line-8"].exists)
        keepScreenshot("lyrics-synced")

        // A tap on a line plays from it: the Mac is asked to seek there, and the line lights.
        first.tap()
        XCTAssertTrue(wait(for: first, toBeSelected: true, timeout: 10), "the song plays from the tapped line")

        // The next song has plain lyrics.
        tapControl("lyrics-next")
        let plain = app.staticTexts["lyrics-line-0"]
        XCTAssertTrue(plain.waitForExistence(timeout: 10))
        XCTAssertEqual(plain.label, "Salt and cedar on the window frame")
        keepScreenshot("lyrics-plain")

        // The one after has none: its cover, title and artist instead.
        tapControl("lyrics-next")
        XCTAssertTrue(app.staticTexts["The Long Pier"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["lyrics-line-0"].exists)
        XCTAssertFalse(app.staticTexts["lyrics-line-0"].exists)
        keepScreenshot("lyrics-none")

        // Back to Now Playing, where a song without lyrics has no Lyrics button.
        tapControl("lyrics-close")
        XCTAssertTrue(app.descendants(matching: .any)["now-playing-art"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["lyrics-close"].exists, "the Lyrics view has closed")
        XCTAssertFalse(app.buttons["lyrics-button"].waitForExistence(timeout: 2))
    }

    /// A picture of the screen kept with the test's results (for looking at the view beside the Mac's window).
    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The controls fade a few seconds after the last touch: a tap on the song's title above the words (which does nothing
    /// else) shows them again for long enough to use one.
    private func tapControl(_ name: String) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        let control = app.buttons[name]
        XCTAssertTrue(control.waitForExistence(timeout: 2), "\(name) shows after a tap")
        control.tap()
    }

    private func wait(for element: XCUIElement, toBeSelected selected: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.isSelected == selected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }
}
