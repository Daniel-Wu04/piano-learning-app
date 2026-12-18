import XCTest

/// Test 9: the sheet music.
@MainActor
final class SheetTests: PianoUITestCase {
    func test09_sheetSwitch() {
        launch()
        XCTAssertEqual(state().sheet, "none")

        segment("display-picker", "Sheet").tap()
        waitForState("the sheet loads all 58 notes", timeout: 30) { $0.view == "sheet" && $0.sheet == "loaded:58" }
        XCTAssertTrue(sheetView.exists, "no sheet view")

        segment("display-picker", "Keys").tap()
        let keys = waitForState("back on the keys") { $0.view == "keys" }
        XCTAssertEqual(keys.sheet, "loaded:58", "the sheet stays loaded while the keys show")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "falling-notes").firstMatch.exists)

        segment("display-picker", "Sheet").tap()
        let again = waitForState("the sheet again") { $0.view == "sheet" }
        XCTAssertEqual(again.sheet, "loaded:58", "switching back to the sheet is instant: it is still loaded")
    }

    func test09b_sheetTapSwipeAndBack() {
        launch(song: "river-flows-in-you", ["-paused"])
        segment("display-picker", "Sheet").tap()
        let start = waitForState("the sheet loads all 527 notes", timeout: 30) { $0.sheet == "loaded:527" }
        assertCursorVisible("once the sheet loaded")

        // A tap well to the right of the cursor jumps to a later step.
        sheetView.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let jumped = waitForState("a tap on the score jumps later") { $0.songTime > start.songTime + 0.5 }
        XCTAssertGreaterThan(jumped.songTime, 0, "the tap should land on a step of the song")
        assertCursorVisible("after the tap")

        // A finger swipe drags through the song: left goes forward, right goes back, and the score
        // stays under the cursor once the finger has lifted.
        sheetView.swipeLeft()
        let swipedLeft = waitForState("a swipe left moves the song later") { !$0.scrubbing && $0.songTime > jumped.songTime + 0.05 }
        assertCursorVisible("right after a swipe left")
        sheetView.swipeRight()
        waitForState("a swipe right moves the song earlier") { !$0.scrubbing && $0.songTime < swipedLeft.songTime - 0.05 }
        assertCursorVisible("right after a swipe right")

        // A swipe lands between steps; a tap puts the song back on one, where it waits for the keys.
        sheetView.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()

        // Play the step the song waits at, let it move on one step. Keys are judged only while the
        // song runs, so the song is started first; it keeps waiting at the step for its keys.
        let step = waitForState("the song waits at the step") { $0.waiting && !$0.pending.isEmpty }
        app.buttons["play-pause"].tap()
        waitForState("the song runs and waits at the same step") { $0.playing && $0.waiting && $0.pending == step.pending }
        for midi in step.pending { tapKey(midi) }
        waitForState("the step is played") { $0.hit >= step.hit + step.pending.count }
        waitForState("the song moves on one step", timeout: 15) { $0.songTime > step.songTime + 0.01 && $0.waiting }
        assertCursorVisible("after the song moved on one step")

        // Back with the sheet showing, then the song again.
        app.buttons["back"].tap()
        assertSongListShowing()
        openSong("river-flows-in-you")
        waitForState("the sheet loads again", timeout: 30) { $0.view == "sheet" && $0.sheet == "loaded:527" }
        XCTAssertTrue(sheetView.exists)
    }
}
