import PianoCore
import XCTest

/// Tests 38 to 40: the microphone as a third key input, through the test microphone (`-mic test`): no
/// audio and no permission question; while the microphone is wanted, every on-screen key counts as
/// heard by it. The Microphone switch and its caption, the keys the listener is told to expect, and
/// heard wrong keys, which count but never rewind.
@MainActor
final class MicTests: PianoUITestCase {
    // MARK: Test 38

    func test38_microphoneSwitchIsRemembered() {
        // Under -uitest without -mic on (or -mic test) the app makes no microphone.
        launch()
        let plain = state()
        XCTAssertEqual(plain.mic, "none", "no microphone in a plain tap-test launch. State: \(plain)")

        // The test microphone listens while the switch is on, which it is until switched off.
        app.terminate()
        launch(["-mic", "test"])
        waitForState("the test microphone listens") { $0.mic == "listening" }
        openPracticePanel()
        let row = app.buttons["toggle-microphone"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Microphone row in the Practice panel")
        waitForSwitch(row, "1")
        waitForCaption("Listening")

        tapPracticeSwitch("toggle-microphone")
        let off = waitForState("the microphone is off") { $0.mic == "off" }
        XCTAssertEqual(off["micExpected"], "-", "nothing is expected with the switch off. State: \(off)")
        waitForSwitch(row, "0")
        waitForCaption("Off")

        // The switch is remembered for the whole app.
        app.terminate()
        launch(resetPrefs: false, ["-mic", "test"])
        let reopened = state()
        XCTAssertEqual(reopened.mic, "off", "the switch is remembered. State: \(reopened)")
        assertStateStays("the microphone stays off", for: 1) { $0.mic == "off" && $0["micExpected"] == "-" }

        tapPracticeSwitch("toggle-microphone")
        waitForState("the microphone listens again") { $0.mic == "listening" }
        waitForSwitch(app.buttons["toggle-microphone"], "1")
        waitForCaption("Listening")
    }

    // MARK: Test 39

    func test39_expectedKeysFollowTheSong() {
        // Wait for me: while the song waits, the keys of the step it waits for and of the next step.
        launch(["-mic", "test"])
        let steps = songSteps()
        let waiting = waitForState("the song waits for keys", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
        XCTAssertEqual(waiting.mic, "listening")
        guard let index = steps.firstIndex(where: { abs($0.start - waiting.songTime) < 0.011 }), index + 2 < steps.count else {
            return XCTFail("no step of the song at \(waiting.songTime), or too few after it. State: \(waiting)")
        }
        XCTAssertEqual(Set(waiting.pending), steps[index].keys, "the test's steps must match the song's. State: \(waiting)")
        let waitedFor = Self.text(steps[index].keys.union(steps[index + 1].keys))
        waitForState("the waiting step and the next are expected: \(waitedFor)") { $0["micExpected"] == waitedFor }
        assertStateStays("they stay expected while the song waits", for: 0.5) { $0["micExpected"] == waitedFor && $0.waiting }

        // Its keys pressed, the step is done: the next two steps are expected.
        for midi in waiting.pending { tapKey(midi) }
        let next = Self.text(steps[index + 1].keys.union(steps[index + 2].keys))
        let moved = waitForState("the step is hit and the next two steps are expected: \(next)", timeout: 5) {
            $0.hit >= waiting.hit + waiting.pending.count && $0["micExpected"] == next
        }
        XCTAssertEqual(moved.micKeys, waiting.micKeys + waiting.pending.count, "the taps count as heard keys. State: \(moved)")

        // Paused: keys are not judged, so nothing is expected until play is pressed.
        app.terminate()
        launch(["-mic", "test", "-paused"])
        waitForState("paused with the microphone listening") { $0.mic == "listening" && !$0.playing }
        assertStateStays("nothing is expected while the song is paused", for: 1) { $0["micExpected"] == "-" && !$0.playing }
        app.buttons["play-pause"].tap()
        let opening = Self.text(steps[0].keys.union(steps[1].keys))
        waitForState("once the song plays, its first two steps are expected: \(opening)") { $0.playing && $0["micExpected"] == opening }

        // Listen: the player plays nothing, so nothing is expected.
        app.terminate()
        launch(["-mic", "test", "-mode", "listen"])
        waitForState("the app plays the song", timeout: 10) { $0.mode == "listen" && $0.playing && $0.autoLit > 0 }
        assertStateStays("nothing is expected in Listen", for: 1.5) { $0["micExpected"] == "-" && $0.mic == "listening" }
    }

    // MARK: Test 40

    func test40_heardWrongKeysNeverRewind() {
        // Rewind on mistakes is on, and three wrong keys in three seconds would rewind. They are heard
        // by the (test) microphone, which mishears now and then, so they flash and count but never
        // rewind. That the same taps from the on-screen keyboard do rewind is RewindTests.test15.
        launch(["-mic", "test", "-rewind", "on", "-rewindmethod", "5s"])
        let waiting = waitForState("the song waits for keys", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
        XCTAssertEqual(waiting.rewind, "on")
        XCTAssertEqual(waiting.mic, "listening")
        XCTAssertEqual(waiting.wrong, 0)
        XCTAssertEqual(waiting.micKeys, 0)

        let start = Date()
        var tapTimes: [TimeInterval] = []
        for midi in wrongKeys(avoiding: waiting.pending) {
            tapKey(midi)
            tapTimes.append(Date().timeIntervalSince(start))
        }
        XCTAssertEqual(tapTimes.count, 3)
        // The spacing of the three taps, for the log: a rewind counts them within 3.0 s.
        NSLog("mic test: three wrong keys tapped at %@ s", tapTimes.map { String(format: "%.2f", $0) }.joined(separator: ", "))

        let wrong = waitForState("three wrong keys", timeout: 5) { $0.wrong == 3 }
        XCTAssertEqual(wrong.flashes, 3, "each wrong key flashes. State: \(wrong)")
        XCTAssertEqual(wrong.micKeys, 3, "the three taps were heard by the microphone. State: \(wrong)")
        assertStateStays("heard wrong keys never rewind", for: 2) {
            $0.rewinds == 0 && $0.countdown == nil && $0["songTime"] == waiting["songTime"] && $0.wrong == 3
        }

        // The keys the song waits for still hit, and the song moves on.
        for midi in waiting.pending { tapKey(midi) }
        let played = waitForState("the step is hit and the song moves on", timeout: 5) {
            $0.hit >= waiting.hit + waiting.pending.count && $0.songTime > waiting.songTime
        }
        XCTAssertEqual(played.rewinds, 0)
        XCTAssertEqual(played.wrong, 3)
    }

    // MARK: Helpers

    /// The song's steps, both hands, in time order: notes starting within 0.03 s of a step's first
    /// note belong to that step (as in `PracticeSession`).
    private func songSteps() -> [(start: Double, keys: Set<Int>)] {
        guard let song else {
            XCTFail("no song")
            return []
        }
        var steps: [(start: Double, keys: Set<Int>)] = []
        for note in song.notes.sorted(by: { $0.start < $1.start }) {
            if let last = steps.last, note.start - last.start <= 0.03 + 1e-9 {
                steps[steps.count - 1].keys.insert(note.midi)
            } else {
                steps.append((start: note.start, keys: [note.midi]))
            }
        }
        return steps
    }

    /// The test state's form of a key set: sorted, comma separated, "-" when empty.
    private static func text(_ keys: Set<Int>) -> String {
        keys.isEmpty ? "-" : keys.sorted().map(String.init).joined(separator: ",")
    }

    /// Waits until the caption under the Microphone row reads `text`.
    private func waitForCaption(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let caption = app.staticTexts["microphone-status"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "no caption under the Microphone row", file: file, line: line)
        let reads = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: caption)
        XCTAssertEqual(XCTWaiter().wait(for: [reads], timeout: 5), .completed, "the caption reads \"\(caption.label)\", not \"\(text)\"", file: file, line: line)
    }

    /// Waits until the switch row `row` reads `value` ("1" on, "0" off).
    private func waitForSwitch(_ row: XCUIElement, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let reads = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [reads], timeout: 5), .completed, "the Microphone switch reads \(String(describing: row.value)), not \(value)", file: file, line: line)
    }
}
