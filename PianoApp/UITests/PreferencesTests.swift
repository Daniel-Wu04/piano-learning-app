import XCTest

/// Test 12: choices made by tapping are remembered, per song or for the whole app.
@MainActor
final class PreferencesTests: PianoUITestCase {
    func test12_savedChoices() {
        launch(["-paused"])
        chooseMode("intime")
        chooseHands("left")
        for _ in 0..<4 { app.buttons["speed-down"].tap() }
        setLoop(from: 2, to: 3)
        tapPracticeSwitch("toggle-letters")
        segment("display-picker", "Sheet").tap()
        waitForState("all six choices are set") {
            $0.mode == "intime" && $0.hands == "left" && abs($0.speed - 0.8) < 0.001
                && $0.loop == "2:3" && $0.letters == "off" && $0.view == "sheet"
        }

        app.terminate()
        launch(resetPrefs: false)
        XCTAssertEqual(app.launchArguments, ["-uitest", "-autostart", "-song", "demo-c-major"])
        let restored = state()
        XCTAssertEqual(restored.mode, "intime")
        XCTAssertEqual(restored.hands, "left")
        XCTAssertEqual(restored.speed, 0.8, accuracy: 0.001)
        XCTAssertEqual(restored.loop, "2:3")
        XCTAssertEqual(restored.letters, "off")
        XCTAssertEqual(restored.view, "sheet")

        // Another song: its own (default) mode, hands, speed and loop; the app-wide letters and Sheet.
        app.buttons["back"].tap()
        assertSongListShowing()
        openSong("river-flows-in-you")
        let river = state()
        XCTAssertEqual(river.mode, "wait")
        XCTAssertEqual(river.hands, "both")
        XCTAssertEqual(river.speed, 1.0, accuracy: 0.001)
        XCTAssertEqual(river.loop, "-")
        XCTAssertEqual(river.letters, "off")
        XCTAssertEqual(river.view, "sheet")
    }
}
