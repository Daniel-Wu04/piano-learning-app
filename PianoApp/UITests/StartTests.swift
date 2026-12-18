import XCTest

/// Test 22: a song opened from the list stands still until the player starts it.
@MainActor
final class StartTests: PianoUITestCase {
    func test22_startButton() {
        // Opened as a player opens it (no `-autostart`): nothing moves, the Start button shows.
        launch(autostart: false, [])
        let start = app.buttons["start-button"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "no Start button")
        let opened = state()
        XCTAssertEqual(opened["started"], "false")
        XCTAssertFalse(opened.playing, "the song must not play before Start")
        XCTAssertEqual(statusText, "Ready")
        assertStateStays("the song stands still before Start", for: 1.5) {
            abs($0.songTime - opened.songTime) < 0.005 && !$0.playing
        }
        XCTAssertGreaterThanOrEqual(start.frame.height, 100, "the Start button should be large")
        XCTAssertGreaterThanOrEqual(start.frame.width, 300, "the Start button should be large")

        // A key pressed before Start is received but not judged.
        tapKey(72)
        let pressed = waitForState("the key press arrives") { $0.keyDowns == opened.keyDowns + 1 }
        XCTAssertEqual(pressed.wrong, 0, "a key before Start is not a wrong key")
        XCTAssertEqual(pressed.hit, 0, "a key before Start does not hit")
        XCTAssertEqual(pressed["started"], "false", "a key does not start the song")

        // Start: the button goes and the song runs.
        start.tap()
        let running = waitForState("the song starts") { $0["started"] == "true" && $0.playing }
        waitForState("the song moves") { $0.songTime > running.songTime + 0.2 }
        XCTAssertFalse(app.buttons["start-button"].exists, "the Start button stays after Start")

        // The play button in the top bar starts the song too.
        launch(autostart: false, [])
        XCTAssertTrue(app.buttons["start-button"].waitForExistence(timeout: 10), "no Start button")
        app.buttons["play-pause"].tap()
        waitForState("play starts the song") { $0["started"] == "true" && $0.playing }
        XCTAssertFalse(app.buttons["start-button"].exists, "the Start button stays after play")

        // Restart counts as starting.
        launch(autostart: false, [])
        XCTAssertTrue(app.buttons["start-button"].waitForExistence(timeout: 10), "no Start button")
        app.buttons["restart"].tap()
        waitForState("restart starts the song") { $0["started"] == "true" && $0.playing }

        // A song opened from the list (not by a launch option) waits for Start as well.
        launch(song: nil, autostart: false, [])
        openSong("demo-c-major")
        XCTAssertTrue(app.buttons["start-button"].waitForExistence(timeout: 10), "no Start button after opening from the list")
        XCTAssertEqual(state()["started"], "false")
    }

    /// Test 23: a tap on the falling notes pauses and resumes; a drag still scrolls and does not pause.
    func test23_tapTheNotesToPause() {
        launch(["-mode", "listen", "-speed", "0.5"])
        waitForState("the song runs") { $0.playing && $0.songTime > -1.5 }
        let centre = fallingNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))

        centre.tap()
        let paused = waitForState("a tap pauses") { !$0.playing }
        assertStateStays("the song stands still while paused", for: 1.0) {
            abs($0.songTime - paused.songTime) < 0.005
        }
        centre.tap()
        waitForState("a tap resumes") { $0.playing && $0.songTime > paused.songTime + 0.1 }

        // A drag scrolls and leaves play / pause alone, whichever of the two is on.
        let before = state()
        dragVertically(fallingNotes, from: 0.3, by: 150)
        let dragged = waitForState("the drag moved the song") { !$0.scrubbing && $0.songTime > before.songTime + 0.3 }
        XCTAssertTrue(dragged.playing, "a drag must not pause a playing song")
        centre.tap()
        let pausedAgain = waitForState("paused again") { !$0.playing }
        dragVertically(fallingNotes, from: 0.3, by: 150)
        let draggedPaused = waitForState("the drag moved the paused song") { !$0.scrubbing && $0.songTime > pausedAgain.songTime + 0.3 }
        XCTAssertFalse(draggedPaused.playing, "a drag must not start a paused song")

        // A short, quick drag (45 pt up from near the keys) is still a drag: it moves the song back
        // and does not count as a tap. This exact drag once started the song instead.
        dragVertically(fallingNotes, from: 0.9, by: -45)
        let nudged = waitForState("the short drag moved the song") { !$0.scrubbing && $0.songTime < draggedPaused.songTime - 0.1 }
        assertStateStays("a short drag does not start the paused song", for: 1.0) { !$0.playing }
        XCTAssertFalse(nudged.playing, "a short drag must not count as a tap")

        // Before the song was started, a tap on the notes starts it.
        launch(autostart: false, [])
        XCTAssertTrue(app.buttons["start-button"].waitForExistence(timeout: 10), "no Start button")
        fallingNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).tap()
        waitForState("a tap on the notes starts the song") { $0["started"] == "true" && $0.playing }
    }
}
