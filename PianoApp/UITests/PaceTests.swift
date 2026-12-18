import XCTest

/// Tests 24 and 25: My pace, the way to play where the song moves only when the player plays.
@MainActor
final class PaceTests: PianoUITestCase {
    // MARK: Test 24

    func test24_myPace() {
        // Speed 0.25 plays no part in My pace. In Wait for me it would stretch the 2 s count-in to
        // 8 s and each 0.5 s step of the demo to 2 s.
        launch(["-mode", "pace", "-hands", "right", "-speed", "0.25"])
        let launched = Date()
        XCTAssertEqual(state().mode, "pace")
        XCTAssertEqual(app.buttons["mode-picker"].label, "My pace")

        let first = waitForState("the song waits at 0 s", timeout: 3) {
            $0.waiting && abs($0.songTime - 0.0) < 0.001
        }
        let countIn = Date().timeIntervalSince(launched)
        XCTAssertEqual(first.pending, [60])

        let tapStart = Date()
        tapKey(60)
        let tapped = Date()
        let second = waitForState("the song slides on and waits at 0.5 s", timeout: 1) {
            $0.waiting && abs($0.songTime - 0.5) < 0.001
        }
        // How close the two waits come to their limits, for the log.
        NSLog(
            "my pace test: waiting at 0 s %.2f s after the launch; the tap took %.2f s, then waiting at 0.5 s after %.2f s",
            countIn, tapped.timeIntervalSince(tapStart), Date().timeIntervalSince(tapped)
        )
        XCTAssertEqual(second.pending, [62])
        XCTAssertEqual(second.hit, 1)
        XCTAssertEqual(second.wrong, 0)
        // The left hand is the app's: its note of 0.5 s sounds while the song waits there.
        XCTAssertEqual(second.autoHands, "L", "only left-hand keys may be lit by the app")

        // The other 28 of the right hand's 29 steps.
        var stepsPlayed = 1
        while stepsPlayed < 40 {
            if playStep().isEmpty { break }
            stepsPlayed += 1
        }
        let done = waitForState("the song finishes", timeout: 10) { $0.finished }
        XCTAssertEqual(stepsPlayed, 29)
        XCTAssertEqual(done.hit, 29)
        XCTAssertEqual(done.wrong, 0)
        XCTAssertEqual(done.summary, "shown")
        let wrongNotes = app.staticTexts["summary-wrong"]
        XCTAssertTrue(wrongNotes.waitForExistence(timeout: 5), "no summary card")
        XCTAssertEqual(wrongNotes.label, "0 wrong notes")
    }

    // MARK: Test 25

    func test25_myPaceFromTheMenu() {
        launch(["-paused"])
        XCTAssertEqual(state().mode, "wait")
        chooseMode("pace")
        waitForState("the mode is My pace") { $0.mode == "pace" }
        XCTAssertEqual(app.buttons["mode-picker"].label, "My pace")

        // Chosen by tapping, so it is saved for this song.
        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().mode, "pace", "My pace is remembered for the song")
        XCTAssertEqual(app.buttons["mode-picker"].label, "My pace")
    }
}
