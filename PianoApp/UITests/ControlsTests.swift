import PianoCore
import XCTest

/// Tests 5, 6, 7, 8, 10, 11 and 14: the controls of the practice screen.
@MainActor
final class ControlsTests: PianoUITestCase {
    // MARK: Test 5

    /// The play/pause and restart buttons must not move when the status text or a choice changes.
    private func assertTopBarButtons(at frames: (CGRect, CGRect), _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.buttons["play-pause"].frame, frames.0, "play/pause moved \(when)", file: file, line: line)
        XCTAssertEqual(app.buttons["restart"].frame, frames.1, "restart moved \(when)", file: file, line: line)
    }

    func test05_waysToPlay() {
        launch()
        XCTAssertEqual(state().mode, "wait")
        waitForStatus("Waiting for you") { $0 == "Waiting for you" }
        let buttons = (app.buttons["play-pause"].frame, app.buttons["restart"].frame)

        chooseMode("listen")
        waitForState("mode is Listen") { $0.mode == "listen" }
        waitForStatus("Listening") { $0 == "Listening" }
        XCTAssertEqual(app.buttons["mode-picker"].label, "Listen")
        assertTopBarButtons(at: buttons, "with the status \"Listening\"")
        waitForState("the app sounds notes while playing", timeout: 8) { $0.playing && $0.autoLit > 0 }
        let before = state()
        tapKey(60)
        tapKey(72)
        let after = waitForState("both taps arrive") { $0.keyDowns >= before.keyDowns + 2 }
        XCTAssertEqual(after.hit, before.hit, "a key tap in Listen must not hit")
        XCTAssertEqual(after.wrong, before.wrong, "a key tap in Listen must not count wrong")
        XCTAssertEqual(after.mode, "listen")

        chooseMode("intime")
        waitForState("mode is Play in time") { $0.mode == "intime" }
        waitForStatus("starts with Score") { $0.hasPrefix("Score") }
        assertTopBarButtons(at: buttons, "with the status \"\(statusText)\"")

        chooseMode("wait")
        waitForState("mode is Wait for me") { $0.mode == "wait" }
        XCTAssertEqual(app.buttons["mode-picker"].label, "Wait for me")
        XCTAssertFalse(app.buttons["mode-wait"].exists, "picking a way to play closes the menu")

        // After pausing the status reads "Paused", or "Waiting for you" when the song waits at a step.
        app.buttons["play-pause"].tap()
        waitForState("paused") { !$0.playing }
        assertTopBarButtons(at: buttons, "with the status \"\(statusText)\" after pausing")
    }

    // MARK: Test 6

    func test06_hands() {
        launch()
        XCTAssertEqual(state().hands, "both")

        // Nothing may build the top bar again while the song runs. When the screen rebuilt the
        // controls every frame, SwiftUI at times redrew a picker between a tap's touch-up and the
        // picker reporting it, which set the old choice back: about 1 picker tap in 20 was lost.
        let running = waitForState("the song runs") { $0.playing && Int($0["controlsBuilt"]) != nil }
        assertStateStays("the top bar is not rebuilt while the song runs", for: 1) {
            $0["controlsBuilt"] == running["controlsBuilt"]
        }

        chooseHands("left")
        let left = waitForState("hands Left, and the app sounds the right hand", timeout: 8) {
            $0.hands == "left" && $0.playing && $0.autoLit > 0
        }
        XCTAssertEqual(left.autoHands, "R", "in Left only right-hand keys may be lit by the app")
        let leftPending = waitForState("the song waits for the left hand") { $0.waiting && !$0.pending.isEmpty }
        for midi in leftPending.pending {
            let hands = song?.notes.filter { $0.midi == midi && abs($0.start - leftPending.songTime) < 0.035 }.map(\.hand.rawValue)
            XCTAssertEqual(hands, ["L"], "pending key \(midi) in Left should be a left-hand note")
        }

        chooseHands("right")
        let right = waitForState("hands Right, and the app sounds the left hand", timeout: 8) {
            $0.hands == "right" && $0.autoLit > 0
        }
        XCTAssertEqual(right.autoHands, "L", "in Right only left-hand keys may be lit by the app")

        chooseHands("both")
        let both = waitForState("hands Both, nothing sounded by the app") { $0.hands == "both" && $0.autoLit == 0 }
        XCTAssertEqual(both.autoHands, "")
        XCTAssertEqual(app.buttons["hands-picker"].label, "Both hands")
    }

    // MARK: Test 7

    func test07_speed() {
        launch(["-paused"])
        let up = app.buttons["speed-up"]
        let down = app.buttons["speed-down"]
        let label = app.buttons["speed-value"]
        XCTAssertEqual(label.label, "100%")

        up.tap()
        waitForState("plus once is 1.05") { abs($0.speed - 1.05) < 0.001 }
        XCTAssertEqual(label.label, "105%")

        down.tap()
        down.tap()
        waitForState("minus twice is 0.95") { abs($0.speed - 0.95) < 0.001 }
        XCTAssertEqual(label.label, "95%")

        var taps = 0
        while down.isEnabled, taps < 30 {
            down.tap()
            taps += 1
        }
        waitForState("minus until it stops is 0.25") { abs($0.speed - 0.25) < 0.001 }
        XCTAssertEqual(label.label, "25%")
        XCTAssertFalse(down.isEnabled)
        down.tap()
        assertStateStays("minus at the bottom stays at 0.25") { abs($0.speed - 0.25) < 0.001 }
        XCTAssertEqual(label.label, "25%")

        taps = 0
        while up.isEnabled, taps < 40 {
            up.tap()
            taps += 1
        }
        waitForState("plus until it stops is 1.50") { abs($0.speed - 1.5) < 0.001 }
        XCTAssertEqual(label.label, "150%")
        XCTAssertFalse(up.isEnabled)
        up.tap()
        assertStateStays("plus at the top stays at 1.50") { abs($0.speed - 1.5) < 0.001 }
        XCTAssertEqual(label.label, "150%")
    }

    // MARK: Test 8

    func test08_loopAndClearingTheAppsKeys() {
        launch()
        openPracticePanel()
        let loopButton = app.buttons["loop-button"]
        XCTAssertEqual(loopButton.label, "Off")

        setLoop(from: 2, to: 3)
        let looped = waitForState("loop is bars 2 to 3") { $0.loop == "2:3" }
        XCTAssertEqual(loopButton.label, "2–3")
        // Bar 2 of the demo starts at 2.0 s; the song jumps there (and waits there in Wait for me).
        XCTAssertGreaterThanOrEqual(looped.songTime, 1.0, "the song should jump to the loop's start")
        XCTAssertLessThanOrEqual(looped.songTime, 2.5, "the song should jump to the loop's start")

        loopButton.tap()
        let off = app.buttons["loop-off"]
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        off.tap()
        waitForState("loop is off") { $0.loop == "-" }
        XCTAssertEqual(loopButton.label, "Off")

        // Listen: pausing switches off the keys the app lit; so does restart.
        chooseMode("listen")
        waitForState("the app sounds notes", timeout: 8) { $0.mode == "listen" && $0.playing && $0.autoLit > 0 }
        app.buttons["play-pause"].tap()
        let paused = waitForState("paused") { !$0.playing }
        XCTAssertEqual(paused.autoLit, 0, "pause must clear the keys the app lit")

        app.buttons["play-pause"].tap()
        waitForState("the app sounds notes again", timeout: 8) { $0.playing && $0.autoLit > 0 }
        app.buttons["restart"].tap()
        let restarted = waitForState("restart goes back to the lead-in") { $0.songTime < 0 }
        XCTAssertEqual(restarted.autoLit, 0, "restart must clear the keys the app lit")
    }

    // MARK: Test 10

    func test10_practiceSwitches() {
        launch(["-paused"])
        let start = state()
        XCTAssertEqual(start.letters, "on")
        XCTAssertEqual(start.fingers, "on")
        XCTAssertEqual(start.fingerMode, "shifts")
        XCTAssertEqual(start.rewind, "off")

        tapPracticeSwitch("toggle-letters")
        waitForState("letters off") { $0.letters == "off" }
        XCTAssertEqual(app.buttons["toggle-letters"].value as? String, "0")
        XCTAssertEqual(state().fingers, "on", "the letters switch must not touch finger numbers")

        tapPracticeSwitch("toggle-rewind")
        let rewind = waitForState("rewind on") { $0.rewind == "on" }
        XCTAssertEqual(app.buttons["toggle-rewind"].value as? String, "1")
        XCTAssertEqual(rewind.letters, "off", "the rewind switch must not touch the letters")

        // The three finger settings, each shown on the Finger numbers button.
        let settings = [("always", "Always", "on"), ("off", "Off", "off"), ("shifts", "At hand shifts", "on")]
        for (name, label, fingers) in settings {
            chooseFingers(name)
            let now = waitForState("finger numbers \(name)") { $0.fingerMode == name }
            XCTAssertEqual(now.fingers, fingers, "fingers with the setting \(name)")
            XCTAssertEqual(app.buttons["finger-mode"].label, label)
            XCTAssertEqual(now.letters, "off", "the finger setting must not touch the letters")
            XCTAssertEqual(now.rewind, "on", "the finger setting must not touch rewind")
        }
    }

    // MARK: Test 11

    private var progressStrip: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "progress-strip").firstMatch
    }

    private func stripPoint(_ fraction: Double) -> XCUICoordinate {
        progressStrip.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
    }

    func test11_progressStrip() {
        launch(["-paused"])
        guard let end = song?.endTime else { return XCTFail("no song") }

        stripPoint(0.5).tap()
        let middle = waitForState("a tap in the middle jumps to the middle") { $0.songTime > 0 }
        XCTAssertEqual(middle.songTime, end / 2, accuracy: 0.05 * end / 2, "tap in the middle")

        stripPoint(0.25).press(forDuration: 0.2, thenDragTo: stripPoint(0.75))
        let dragged = waitForState("the drag ends near 75 percent") { $0.songTime > end / 2 + 0.05 * end }
        XCTAssertEqual(dragged.songTime, 0.75 * end, accuracy: 0.03 * end, "drag from 25 to 75 percent")

        // Listen, slowed down so the next note after the jump is about 2 s away: a jump switches
        // off every key the app had lit.
        launch(["-mode", "listen", "-speed", "0.25", "-seek", "1"])
        waitForState("the app sounds notes", timeout: 8) { $0.playing && $0.autoLit > 0 }
        // 0.1 s after the step at 7.0 s (a landing within 0.03 s of a chord moves back onto the chord,
        // which the app would then sound); the next notes start at 7.5 s.
        let target = 7.1
        stripPoint(target / end).tap()
        let jumped = waitForState("the jump in Listen lands near \(target) s") { abs($0.songTime - target) < 0.3 }
        XCTAssertEqual(jumped.autoLit, 0, "a jump must clear the keys the app lit")
    }

    // MARK: Test 14

    func test14_dragTheFallingNotes() {
        // Paused at a known place: dragging the notes down brings later notes to the line (the song
        // moves forward by drag distance / points per second), dragging up goes back, and the song
        // stays paused. A drop within 0.12 s of a bar or note start snaps to it, hence the accuracy.
        launch(song: "river-flows-in-you", ["-paused", "-seek", "20"])
        let notes = fallingNotes
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "no falling notes")
        let height = landscapeFrame(notes.frame).height
        XCTAssertGreaterThan(height, 260, "the falling notes are too short for a 200 pt drag")
        let shift = 200 / (height / FallingGeometry.defaultSecondsVisible)
        let start = waitForState("paused at about 20 s") { abs($0.songTime - 20) < 0.1 }
        XCTAssertFalse(start.playing)

        dragVertically(notes, from: 0.1, by: 200)
        let down = waitForState("a drag down moves the song forward") { !$0.scrubbing && $0.songTime > start.songTime + 0.2 }
        XCTAssertEqual(down.songTime, start.songTime + shift, accuracy: 0.15, "a drag of 200 pt down")
        XCTAssertFalse(down.playing, "a paused song stays paused after a drag")

        dragVertically(notes, from: 0.9, by: -200)
        let up = waitForState("a drag up moves the song back") { !$0.scrubbing && $0.songTime < down.songTime - 0.2 }
        XCTAssertEqual(up.songTime, down.songTime - shift, accuracy: 0.15, "a drag of 200 pt up")
        XCTAssertFalse(up.playing, "a paused song stays paused after a drag")
        XCTAssertEqual(down.autoLit, 0, "a paused drag leaves no key lit")
        XCTAssertEqual(up.autoLit, 0, "a paused drag leaves no key lit")

        // Paused in Listen, a drop on a note start would start that note: a paused jump must neither
        // sound it nor light its key. A note of this song starts at 19.833 s, far from any bar line,
        // and a drop within 0.12 s of a note start lands on it exactly.
        chooseMode("listen")
        let listening = waitForState("mode is Listen") { $0.mode == "listen" }
        let noteStart = 19.833
        dragVertically(notes, from: 0.9, by: (noteStart - listening.songTime) * height / FallingGeometry.defaultSecondsVisible)
        let dropped = waitForState("the drag is over") { !$0.scrubbing && abs($0.songTime - listening.songTime) > 0.05 }
        XCTAssertEqual(dropped.songTime, noteStart, accuracy: 0.006, "the drop lands on the note start (the state shows 2 decimals); before the drag the song was at \(listening.songTime), notes \(height) pt tall")
        XCTAssertFalse(dropped.playing, "a paused song stays paused after a drag")
        XCTAssertEqual(dropped.autoLit, 0, "a paused drag leaves no key lit")

        // Listen with the song playing, at 25 % speed so a song that wrongly kept running under the
        // finger would move about 1 s in the 4 s the finger stays down: it holds still while the finger
        // is down, then carries on playing.
        launch(song: "river-flows-in-you", ["-mode", "listen", "-speed", "0.25", "-seek", "20"])
        let before = waitForState("the song plays", timeout: 8) { $0.playing && $0.songTime > 20.05 }
        let from = fallingNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        from.press(
            forDuration: 0.1,
            thenDragTo: from.withOffset(CGVector(dx: 0, dy: 200)),
            withVelocity: .default,
            thenHoldForDuration: 4
        )
        let landed = waitForState("the drag is over") { !$0.scrubbing }
        XCTAssertTrue(landed.playing, "a playing song carries on after a drag")
        XCTAssertGreaterThan(landed.songTime, before.songTime + shift - 0.2, "the drag moved the song forward")
        XCTAssertLessThan(landed.songTime, before.songTime + shift + 0.6, "the song ran on while the finger was down")
        waitForState("the song keeps moving after the drag", timeout: 8) { $0.songTime > landed.songTime + 0.2 }
    }
}
