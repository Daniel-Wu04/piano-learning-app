import XCTest

/// Tests 2, 3 and 4: playing with the on-screen keys.
@MainActor
final class KeyboardTests: PianoUITestCase {
    /// Plays `count` steps by tapping each pending key, checking after every tap that `hit` rose by
    /// the notes that key has at that step and `wrong` did not move, and that each step is later
    /// than the one before. Returns the keys tapped.
    @discardableResult
    private func playStepsCheckingEachTap(_ count: Int) -> [Int] {
        var tapped: [Int] = []
        var previousTime = -Double.infinity
        for step in 1...count {
            let before = waitForState("step \(step) waits for keys", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
            XCTAssertGreaterThan(before.songTime, previousTime, "step \(step): the song did not move on to a later step")
            previousTime = before.songTime
            var hits = before.hit
            for midi in before.pending {
                let notes = notesOf(midi, atStep: before.songTime)
                XCTAssertGreaterThan(notes, 0, "key \(midi) is pending but has no note at \(before.songTime)")
                tapKey(midi)
                let after = waitForState("tapping key \(midi) hits \(notes) note(s)") { $0.hit >= hits + notes }
                XCTAssertEqual(after.hit, hits + notes, "tapping key \(midi) at step \(step)")
                XCTAssertEqual(after.wrong, 0, "tapping pending key \(midi) counted as wrong")
                hits = after.hit
                tapped.append(midi)
            }
        }
        return tapped
    }

    // MARK: Test 2

    func test02_onScreenKeysWaitForMe() {
        launch()
        let tapped = playStepsCheckingEachTap(8)
        XCTAssertEqual(tapped.count, 16, "the demo's first 8 steps have two keys each")
        let moved = waitForState("the song moves on to step 9", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
        XCTAssertEqual(moved.hit, 16)
        XCTAssertEqual(moved.wrong, 0)
        XCTAssertEqual(moved.songTime, 4.0, accuracy: 0.01, "step 9 of the demo starts at 4.0 s")

        // A key that is not pending: counted wrong, starts one red flash, which then ends.
        // The flash lasts 0.3 s, less than one XCUITest tap takes from touch to the first read
        // (about 0.35 s measured), so `wrongFlash=1` is recorded when it is seen but not required;
        // `flashes` (red flashes started) proves the flash began.
        guard let layout else { return XCTFail("no layout") }
        let wrongKey = layout.highMidi
        XCTAssertFalse(moved.pending.contains(wrongKey))
        tapKey(wrongKey)
        let flashed = waitForState("the wrong tap is counted") { $0.wrong == 1 }
        XCTAssertEqual(flashed.flashes, moved.flashes + 1, "the wrong key should start one red flash")
        XCTAssertLessThanOrEqual(flashed.wrongFlash, 1, "only the wrong key may flash")
        print("wrong key \(wrongKey): wrongFlash at the first read after the tap = \(flashed.wrongFlash)")
        XCTAssertEqual(flashed.hit, 16, "a wrong key must not hit anything")
        waitForState("the red flash ends", timeout: 3) { $0.wrongFlash == 0 }
        XCTAssertEqual(state().wrong, 1)
    }

    func test02b_blackKeyOnScreen() {
        launch(song: "river-flows-in-you")
        guard let layout else { return XCTFail("no layout") }
        let tapped = playStepsCheckingEachTap(3)
        let black = tapped.filter { layout.isBlack($0) }
        XCTAssertFalse(black.isEmpty, "these steps of River Flows in You need black keys; tapped \(tapped)")
        XCTAssertEqual(state().wrong, 0)
    }

    // MARK: Test 3

    /// Plays steps until the song is finished.
    private func playToTheEnd() {
        var steps = 0
        while !state().finished, steps < 40 {
            playStep()
            steps += 1
        }
        waitForState("the song finishes", timeout: 15) { $0.finished }
    }

    private var summaryCard: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "summary-card").firstMatch
    }

    func test03_wholeSongByTouch() {
        launch(["-speed", "1.5"])
        playToTheEnd()
        let done = state()
        XCTAssertEqual(done.hit, 58)
        XCTAssertEqual(done.wrong, 0)
        XCTAssertEqual(done.summary, "shown")
        XCTAssertTrue(summaryCard.waitForExistence(timeout: 5), "no summary card")
        XCTAssertEqual(app.staticTexts["summary-wrong"].label, "0 wrong notes")

        // Play again: back to the lead-in, counters at 0, card gone.
        app.buttons["summary-play-again"].tap()
        let again = waitForState("Play again goes back to the lead-in") { $0.songTime < 0 }
        XCTAssertEqual(again.hit, 0)
        XCTAssertEqual(again.wrong, 0)
        XCTAssertFalse(again.finished)
        XCTAssertEqual(again.summary, "none")
        XCTAssertFalse(summaryCard.exists, "the card should be gone")

        // Two steps, then restart: back to the lead-in with counters at 0.
        playStep()
        playStep()
        XCTAssertEqual(state().hit, 4)
        app.buttons["restart"].tap()
        let restarted = waitForState("restart goes back to the lead-in") { $0.songTime < 0 }
        XCTAssertEqual(restarted.hit, 0)
        XCTAssertEqual(restarted.wrong, 0)

        // Finish again; "Songs" on the card goes back to the list.
        playToTheEnd()
        XCTAssertEqual(state().hit, 58)
        XCTAssertTrue(summaryCard.waitForExistence(timeout: 5), "no summary card the second time")
        app.buttons["summary-songs"].tap()
        assertSongListShowing()
    }

    // MARK: Test 4

    func test04_slidingAcrossKeysPressesOnlyTheFirst() {
        launch(["-paused"])
        let before = state()
        // Press C4, slide across D4 onto E4, lift.
        keyCoordinate(60).press(forDuration: 0.3, thenDragTo: keyCoordinate(64))
        let slid = waitForState("the slide's press arrives") { $0.keyDowns >= before.keyDowns + 1 }
        XCTAssertEqual(slid.keyDowns, before.keyDowns + 1, "a slide across three keys must press only the first")
        assertStateStays("one key-down for the whole slide") { $0.keyDowns == before.keyDowns + 1 }

        // A normal tap afterwards still registers.
        tapKey(67)
        let tapped = waitForState("the tap arrives") { $0.keyDowns >= before.keyDowns + 2 }
        XCTAssertEqual(tapped.keyDowns, before.keyDowns + 2)
    }
}
