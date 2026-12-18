import XCTest

/// Tests 29, 30 and 31: Sustain. A key the app plays stays down past the end of its drawn note, until
/// the next bar line. The demo song has a note in each hand every 0.5 s, each 0.5 s long, and a bar
/// line every 2 s, so the number of held keys at a song time is known.
@MainActor
final class SustainTests: PianoUITestCase {
    // MARK: Test 29

    func test29_sustainHoldsToTheBarLine() {
        // Listen at 25 % speed: both hands are the app's, and a bar takes 8 s of real time, so the
        // test has time to read the state inside each range.
        launch(["-mode", "listen", "-speed", "0.25"])
        XCTAssertEqual(state().sustain, "on", "Sustain is on until switched off")

        // The notes that started at 0, 0.5 and 1.0 (two keys each) have ended: six held keys. The two
        // keys of the note that started at 1.5 still sound and are the only ones lit.
        let first = waitForState("song time between 1.6 and 1.95", timeout: 25) { (1.6...1.95).contains($0.songTime) }
        XCTAssertEqual(first.held, 6, "keys held before the first bar line. State: \(first)")
        XCTAssertEqual(first.autoLit, 2, "a held key is not lit. State: \(first)")

        // The bar line at 2.0 let everything go; the notes that start there still sound.
        let second = waitForState("song time between 2.05 and 2.45") { (2.05...2.45).contains($0.songTime) }
        XCTAssertEqual(second.held, 0, "keys held after the bar line. State: \(second)")
        XCTAssertEqual(second.autoLit, 2, "the notes that start at the bar line sound. State: \(second)")

        // The next bar fills up the same way.
        let third = waitForState("song time between 3.6 and 3.95") { (3.6...3.95).contains($0.songTime) }
        XCTAssertEqual(third.held, 6, "keys held before the second bar line. State: \(third)")

        // Pausing lets go of the held keys. Wait for some in the bar from 4 to 6 s, early enough that
        // the pause cannot come after the bar line that would let go anyway.
        let holding = waitForState("keys held in the bar from 4 to 6 s") { (4.5...5.5).contains($0.songTime) && $0.held >= 2 }
        app.buttons["play-pause"].tap()
        let paused = waitForState("the song is paused") { !$0.playing }
        XCTAssertLessThan(paused.songTime, 6.0, "the pause came after the bar line. State: \(paused)")
        XCTAssertEqual(paused.held, 0, "a pause must let go of the held keys. Before the tap: \(holding). After: \(paused)")

        // Switched off, the app lets go at the end of every note: nothing is held.
        launch(["-mode", "listen", "-speed", "0.25", "-sustain", "off"])
        XCTAssertEqual(state().sustain, "off")
        let off = waitForState("song time between 1.6 and 1.95", timeout: 25) { (1.6...1.95).contains($0.songTime) }
        XCTAssertEqual(off.held, 0, "nothing is held with Sustain off. State: \(off)")
        XCTAssertEqual(off.autoLit, 2)
    }

    // MARK: Test 30

    func test30_sustainForTheOtherHand() {
        // Wait for me with the right hand: the left hand is the app's. After the steps at 0, 0.5 and
        // 1.0 the song waits at 1.5, and the left notes of those three steps have ended.
        launch(["-hands", "right"])
        for _ in 0..<3 { playStep() }
        let waiting = waitForState("the song waits at 1.5 s", timeout: 15) { $0.waiting && abs($0.songTime - 1.5) < 0.01 }
        XCTAssertEqual(waiting.held, 3, "left-hand keys held while the song waits. State: \(waiting)")

        // A drag through the song silences the piano: nothing stays held.
        let notes = fallingNotes
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "no falling notes")
        dragVertically(notes, from: 0.1, by: 200)
        let dragged = waitForState("the drag moved the song") { !$0.scrubbing && abs($0.songTime - waiting.songTime) > 0.2 }
        XCTAssertEqual(dragged.held, 0, "a drag must let go of the held keys. State: \(dragged)")
    }

    // MARK: Test 31

    func test31_sustainSwitch() {
        launch(["-paused"])
        XCTAssertEqual(state().sustain, "on")
        openPracticePanel()
        let row = app.buttons["toggle-sustain"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Sustain row in the Practice panel")
        XCTAssertTrue(row.isHittable, "the Sustain row cannot be tapped")
        XCTAssertEqual(row.value as? String, "1")

        tapPracticeSwitch("toggle-sustain")
        waitForState("Sustain off") { $0.sustain == "off" }
        XCTAssertEqual(app.buttons["toggle-sustain"].value as? String, "0")
        XCTAssertEqual(state().letters, "on", "the Sustain switch must not touch the letters")

        // The choice is remembered.
        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().sustain, "off", "the choice was not remembered")

        // A launch option wins for that launch only: the next launch is back to the saved choice.
        app.terminate()
        launch(resetPrefs: false, ["-paused", "-sustain", "on"])
        XCTAssertEqual(state().sustain, "on", "-sustain on did not win over the saved choice")
        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().sustain, "off", "-sustain on was saved")
    }
}
