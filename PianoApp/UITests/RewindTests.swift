import XCTest

/// Tests 15, 16, 17, 26, 27 and 28: Rewind on mistakes (three wrong keys within three seconds send the
/// song back to a place the chosen method works out, then a three second countdown, except in My pace).
/// Tests 15 and 16 use the "5 seconds" method: five seconds back, to the start of that bar.
@MainActor
final class RewindTests: PianoUITestCase {
    // MARK: Test 15

    func test15_rewindOnMistakes() {
        // Wait for me: play the steps up to 9.0 s, where the song waits for 65 and 77. Three wrong keys
        // go back to 9.0 - 5.0 = 4.0 s, which is the start of the bar that begins there.
        launch(["-rewind", "on", "-rewindmethod", "5s"])
        XCTAssertEqual(state().rewind, "on")
        var current = waitForState("the song waits for keys", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
        while current.songTime < 9.0 {
            let before = current.songTime
            playStep()
            current = waitForState("the song waits at the next step", timeout: 15) {
                $0.waiting && !$0.pending.isEmpty && $0.songTime > before
            }
        }
        XCTAssertLessThan(current.songTime, 11.0, "the song went past the steps this test rewinds from")
        XCTAssertEqual(current.wrong, 0)
        XCTAssertEqual(current.rewinds, 0)
        let hitsBefore = current.hit

        let start = Date()
        var tapTimes: [TimeInterval] = []
        for midi in wrongKeys(avoiding: current.pending) {
            tapKey(midi)
            tapTimes.append(Date().timeIntervalSince(start))
        }
        XCTAssertEqual(tapTimes.count, 3)
        // The spacing of the three taps, for the log: the rule counts them within 3.0 s.
        NSLog("rewind test: three wrong keys tapped at %@ s", tapTimes.map { String(format: "%.2f", $0) }.joined(separator: ", "))

        // The song goes back to 4.0 s (the landing) but stands one run-up (1 s at full speed) before it,
        // at 3.0 s, for the whole countdown. Nothing is asked of the player yet.
        let rewound = waitForState("the song rewinds", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(rewound["landing"], "4.000", "the song lands at the start of bar 3")
        XCTAssertEqual(rewound["songTime"], "3.00", "the song stands one second before the landing")
        XCTAssertEqual(rewound.wrong, 3, "the three wrong keys that caused the rewind count")
        XCTAssertEqual(rewound.hit, hitsBefore)
        XCTAssertEqual(rewound.pending, [], "nothing is asked during the run-up")
        XCTAssertNotNil(rewound.countdown, "no countdown after the rewind. State: \(rewound)")
        XCTAssertTrue((1...3).contains(rewound.countdown ?? 0), "the countdown shows 1 to 3. State: \(rewound)")
        let number = app.descendants(matching: .any).matching(identifier: "countdown").firstMatch
        XCTAssertTrue(number.exists, "the countdown is not on the screen")
        XCTAssertTrue((1...3).contains(Int(number.label) ?? 0), "the countdown's label is its number: \(number.label)")

        // During the countdown a pressed key lights up but is not judged. Key 62 is what the song asks
        // for at the landing: it must not hit early either.
        tapKey(62)
        let during = waitForState("the tap arrives", timeout: 5) { $0.keyDowns >= rewound.keyDowns + 1 }
        XCTAssertNotNil(during.countdown, "the countdown was over before the tap landed. State: \(during)")
        XCTAssertEqual(during.hit, hitsBefore, "a key during the countdown must not hit")
        XCTAssertEqual(during.wrong, 3, "a key during the countdown must not count wrong")
        XCTAssertEqual(during["songTime"], "3.00")

        // The countdown runs out; the song runs the last second to the landing and waits there for the
        // first keys again.
        let over = waitForState("the countdown is over", timeout: 6) { $0.countdown == nil }
        XCTAssertEqual(over.rewinds, 1)
        XCTAssertEqual(over.wrong, 3)
        XCTAssertEqual(over.hit, hitsBefore)
        XCTAssertGreaterThanOrEqual(over.songTime, 3.0)
        XCTAssertLessThanOrEqual(over.songTime, 4.0)
        let waiting = waitForState("the song waits for the keys of 4.0 s", timeout: 5) { $0.waiting && $0.pending == [62, 74] }
        XCTAssertEqual(waiting["songTime"], "4.00")
        for midi in waiting.pending { tapKey(midi) }
        // The notes of this step were hit before the rewind, so replaying them need not raise `hit`:
        // the proof that the keys were taken is that the song moves on past the step.
        let played = waitForState("the song moves on past the step at 4.0 s", timeout: 5) { $0.songTime > 4.2 }
        XCTAssertGreaterThanOrEqual(played.hit, hitsBefore)
        XCTAssertEqual(played.wrong, 3)
        XCTAssertEqual(played.rewinds, 1)

        // Play in time: the song does not wait, so only the countdown can hold it still. Keys 49, 51
        // and 54 are in no note of the demo song, so each is wrong whenever it is pressed.
        launch(["-mode", "intime", "-seek", "3", "-rewind", "on", "-rewindmethod", "5s"])
        XCTAssertEqual(state().mode, "intime")
        waitForState("the song plays", timeout: 8) { $0.playing && $0.songTime > 3.0 }
        for midi in [49, 51, 54] { tapKey(midi) }
        let again = waitForState("the song rewinds", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(again.wrong, 3)
        let landing = again.landing ?? .nan
        XCTAssertFalse(landing.isNaN, "no landing in the state. State: \(again)")
        XCTAssertNotNil(again.countdown, "no countdown after the rewind. State: \(again)")
        var reads = 0
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            let now = state()
            if now.countdown == nil { break }
            reads += 1
            XCTAssertEqual(now.songTime, landing - 1.0, accuracy: 0.035, "the song must stand one second before the landing during the countdown. State: \(now)")
            XCTAssertEqual(now.wrong, 3, "nothing counts during the countdown. State: \(now)")
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }
        XCTAssertGreaterThan(reads, 5, "the countdown was not seen running")
        waitForState("the countdown is over", timeout: 6) { $0.countdown == nil }
        waitForState("the song runs on past the landing", timeout: 5) { $0.songTime > landing + 0.3 }
    }

    // MARK: Test 16

    func test16_rewindOffAndListen() {
        // Off: three wrong keys count as wrong and nothing else happens.
        launch(["-rewindmethod", "5s"])
        XCTAssertEqual(state().rewind, "off")
        let waiting = waitForState("the song waits for keys", timeout: 15) { $0.waiting && !$0.pending.isEmpty }
        for midi in wrongKeys(avoiding: waiting.pending) { tapKey(midi) }
        let off = waitForState("three wrong keys", timeout: 5) { $0.wrong == 3 }
        XCTAssertEqual(off.rewinds, 0)
        XCTAssertNil(off.countdown)
        XCTAssertEqual(off["songTime"], waiting["songTime"], "the song must stay where it waits")
        assertStateStays("nothing rewinds with the switch off", for: 1) {
            $0.rewinds == 0 && $0.countdown == nil && $0["songTime"] == waiting["songTime"]
        }

        // On, but in Listen: keys are not judged, so nothing rewinds either.
        tapPracticeSwitch("toggle-rewind")
        waitForState("rewind on") { $0.rewind == "on" }
        chooseMode("listen")
        let listen = waitForState("mode is Listen") { $0.mode == "listen" }
        for midi in [60, 62, 64] { tapKey(midi) }
        let tapped = waitForState("the three taps arrive") { $0.keyDowns >= listen.keyDowns + 3 }
        XCTAssertEqual(tapped.rewinds, 0)
        XCTAssertEqual(tapped.wrong, 3, "keys in Listen are not judged")
        assertStateStays("nothing rewinds in Listen", for: 1) { $0.rewinds == 0 && $0.countdown == nil && $0.wrong == 3 }
    }

    // MARK: Test 17

    func test17_rewindIsRemembered() {
        launch(["-paused"])
        XCTAssertEqual(state().rewind, "off")
        tapPracticeSwitch("toggle-rewind")
        waitForState("rewind on") { $0.rewind == "on" }

        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().rewind, "on", "the choice is remembered")

        // A launch option wins for that launch and is not saved.
        app.terminate()
        launch(resetPrefs: false, ["-paused", "-rewind", "off"])
        XCTAssertEqual(state().rewind, "off", "the launch option wins")

        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().rewind, "on", "the launch option was not saved")
    }

    // MARK: Test 26

    func test26_rewindMethods() {
        // River Flows in You, both hands, Wait for me, started at 10 s: the song waits at 12.47 for key
        // 69. The two steps before that start at 9.683 and 9.217, the bar it is in starts at 10.132,
        // the note at 9.683 lasts 2.767 s, and 12.467 - 5 = 7.467 is in the bar that starts at 6.439.
        let landings: [(method: String, songTime: Double)] = [("notes", 9.217), ("bar", 10.132), ("long", 9.683), ("5s", 6.439)]
        for (method, expected) in landings {
            launch(song: "river-flows-in-you", ["-seek", "10", "-rewind", "on", "-rewindmethod", method])
            XCTAssertEqual(state().rewindMethod, method)
            let waiting = waitForState("the song waits at 12.47 for key 69", timeout: 20) {
                $0.waiting && abs($0.songTime - 12.467) < 0.011 && $0.pending == [69]
            }
            // Key 73 is the next step, 0.2 s later: it would count as an early hit, so it is not used.
            for midi in wrongKeys(avoiding: waiting.pending) { tapKey(midi) }
            let rewound = waitForState("the song rewinds (\(method))", timeout: 5) { $0.rewinds == 1 }
            // The landing is where the method says; the song itself stands one run-up (1 s) before it.
            XCTAssertEqual(rewound.landing ?? .nan, expected, accuracy: 0.035, "\(method) landed in the wrong place. State: \(rewound)")
            XCTAssertEqual(rewound.songTime, (rewound.landing ?? .nan) - 1.0, accuracy: 0.035, "\(method) must stand one second before its landing. State: \(rewound)")
            XCTAssertEqual(rewound.wrong, 3, "\(method)")
            XCTAssertNotNil(rewound.countdown, "no countdown after the \(method) rewind. State: \(rewound)")
            app.terminate()
        }
    }

    // MARK: Test 27

    func test27_rewindMethodPicker() {
        launch(["-paused"])
        XCTAssertEqual(state().rewindMethod, "notes", "the first choice is 2 notes back")
        openPracticePanel()
        let button = app.buttons["rewind-method"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the Rewind to row is missing")
        XCTAssertEqual(button.label, "2 notes back")
        XCTAssertFalse(button.isEnabled, "Rewind to must be disabled while Rewind on mistakes is off")

        tapPracticeSwitch("toggle-rewind")
        waitForState("rewind on") { $0.rewind == "on" }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed, "Rewind to must work once Rewind on mistakes is on")

        let picks: [(name: String, label: String)] = [
            ("bar", "Bar start"), ("long", "Last long note"), ("5s", "5 seconds"), ("notes", "2 notes back"), ("long", "Last long note"),
        ]
        for (name, label) in picks {
            button.tap()
            for option in ["notes", "bar", "long", "5s"] {
                let item = app.buttons["rewind-\(option)"]
                XCTAssertTrue(item.waitForExistence(timeout: 5), "no rewind-\(option) in the open list")
                XCTAssertTrue(item.isHittable, "rewind-\(option) cannot be tapped while the list is open")
            }
            chooseRewindMethod(name)
            waitForState("the method is \(name)") { $0.rewindMethod == name }
            XCTAssertTrue(app.buttons["rewind-bar"].waitForNonExistence(timeout: 5), "the list stayed open after a pick")
            XCTAssertEqual(button.label, label)
        }

        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        XCTAssertEqual(state().rewindMethod, "long", "the choice is remembered")

        // A launch option wins for that launch and is not saved; an unknown name is ignored.
        app.terminate()
        launch(resetPrefs: false, ["-paused", "-rewindmethod", "bar"])
        XCTAssertEqual(state().rewindMethod, "bar", "the launch option wins")
        app.terminate()
        launch(resetPrefs: false, ["-paused", "-rewindmethod", "sideways"])
        XCTAssertEqual(state().rewindMethod, "long", "an unknown name is ignored")
    }

    // MARK: Test 28

    func test28_rewindInMyPace() {
        // In My pace nothing moves until the player presses a key, so a rewind has no countdown.
        launch(["-mode", "pace", "-rewind", "on"])
        XCTAssertEqual(state().mode, "pace")
        let expecting = waitForState("the song expects keys", timeout: 15) { !$0.pending.isEmpty }
        for midi in wrongKeys(avoiding: expecting.pending) { tapKey(midi) }
        let rewound = waitForState("the song rewinds", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(rewound.wrong, 3)
        XCTAssertNil(rewound.countdown, "a rewind in My pace must not start a countdown. State: \(rewound)")
        XCTAssertEqual(rewound.songTime, rewound.landing ?? .nan, accuracy: 0.035, "no run-up in My pace: the song stands at the landing. State: \(rewound)")
        assertStateStays("no countdown follows the rewind", for: 1.5) { $0.countdown == nil && $0.rewinds == 1 }
    }
}
