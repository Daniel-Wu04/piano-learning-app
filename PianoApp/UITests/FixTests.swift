import XCTest

/// Tests 32 to 37: the fixes after the bug hunt. The loop editor opens on the current bar, a loop
/// starts with a run-up, keys are not judged while the song stands still, a change of the way to play
/// while paused sounds nothing, a rewind lands a run-up (1 s of real time) before its landing, and
/// leaving the app pauses the song.
@MainActor
final class FixTests: PianoUITestCase {
    // MARK: Test 32

    func test32_loopEditorOpensOnTheCurrentBar() {
        launch(song: "river-flows-in-you", ["-paused", "-seek", "20"])
        guard let bars = song?.bars else { return XCTFail("no song") }
        // The bar that holds 20 s: the last bar line at or before it, counted from 1.
        let bar = max((bars.lastIndex { $0 <= 20.0 } ?? -1) + 1, 1)
        XCTAssertGreaterThan(bar, 1, "the test needs a song time that is not in the first bar")
        XCTAssertLessThan(bar + 3, bars.count, "the test needs three bars after the current one")
        let start = waitForState("paused at 20 s") { abs($0.songTime - 20) < 0.1 }
        XCTAssertFalse(start.playing)

        openPracticePanel()
        app.buttons["loop-button"].tap()
        let from = app.staticTexts["loop-from-value"]
        let to = app.staticTexts["loop-to-value"]
        XCTAssertTrue(from.waitForExistence(timeout: 5), "the loop steppers did not open")
        XCTAssertEqual(from.label, "\(bar)", "From bar starts at the bar the song is in")
        XCTAssertEqual(to.label, "\(bar + 3)", "To bar starts three bars later")

        app.buttons["loop-on"].tap()
        let looped = waitForState("the loop is on") { $0.loop == "\(bar):\(bar + 3)" }
        XCTAssertFalse(looped.playing)

        // With a loop on the steppers show that loop, not the bar the song is in (the run-up put the
        // song in the bar before the loop).
        app.buttons["loop-button"].tap()
        XCTAssertTrue(app.staticTexts["loop-from-value"].waitForExistence(timeout: 5), "the loop steppers did not open")
        XCTAssertEqual(app.staticTexts["loop-from-value"].label, "\(bar)", "From bar shows the loop that is on")
        XCTAssertEqual(app.staticTexts["loop-to-value"].label, "\(bar + 3)", "To bar shows the loop that is on")
    }

    // MARK: Test 33

    func test33_aLoopStartsWithARunUp() {
        // Bar 2 of the demo starts at 2.0 s; with a loop on, the song stands one second earlier.
        launch(["-paused"])
        setLoop(from: 2, to: 3)
        let looped = waitForState("the loop is bars 2 to 3") { $0.loop == "2:3" }
        XCTAssertEqual(looped.songTime, 1.0, accuracy: 0.011, "the loop starts one second before its first bar. State: \(looped)")
        assertStateStays("a paused song stays at the run-up", for: 1) { $0.loop == "2:3" && abs($0.songTime - 1.0) < 0.011 }

        // Restart goes to the run-up too, never to the song's start.
        app.buttons["restart"].tap()
        let deadline = Date().addingTimeInterval(8)
        var now = state()
        while !(now.playing && now.songTime > 1.2) {
            XCTAssertGreaterThanOrEqual(now.songTime, 0.9, "restart must not go back before the run-up. State: \(now)")
            if Date() > deadline {
                XCTFail("timed out waiting for the song to play on from the run-up. Last state: \(now)")
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            now = state()
        }
        XCTAssertGreaterThanOrEqual(now.songTime, 0.9, "restart must not go back before the run-up. State: \(now)")

        // A remembered loop opens with the run-up as well.
        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        let reopened = waitForState("the remembered loop is on") { $0.loop == "2:3" }
        XCTAssertEqual(reopened.songTime, 1.0, accuracy: 0.011, "a remembered loop opens one second before its first bar. State: \(reopened)")

        // The run-up is a second of real time: at half speed it is half a song second.
        app.terminate()
        launch(["-paused", "-speed", "0.5"])
        setLoop(from: 2, to: 3)
        let slow = waitForState("the loop is bars 2 to 3") { $0.loop == "2:3" }
        XCTAssertEqual(slow.speed, 0.5, accuracy: 0.001)
        XCTAssertEqual(slow.songTime, 1.5, accuracy: 0.011, "at half speed the run-up is half a song second. State: \(slow)")
    }

    // MARK: Test 34

    func test34_keysWhilePausedAreNotJudged() {
        // (a) Play in time with Rewind on mistakes: three wrong keys on a paused song do nothing.
        launch(["-paused", "-mode", "intime", "-rewind", "on", "-seek", "3"])
        let before = waitForState("paused at 3 s in Play in time") { $0.mode == "intime" && !$0.playing && $0.rewind == "on" && abs($0.songTime - 3) < 0.1 }
        for midi in [49, 51, 54] { tapKey(midi) }
        let tapped = waitForState("the three taps arrive") { $0.keyDowns >= before.keyDowns + 3 }
        XCTAssertEqual(tapped.keyDowns, before.keyDowns + 3)
        assertStateStays("keys on a paused song are not judged and rewind nothing", for: 1.5) {
            $0.wrong == before.wrong && $0.rewinds == 0 && $0.countdown == nil && $0["songTime"] == before["songTime"] && !$0.playing
        }

        // (b) Wait for me: the song waits at 2.0 s for two keys; on a paused song they do not hit, and
        // an other key does not count wrong. Once the song plays they hit.
        app.terminate()
        launch(["-paused", "-seek", "2"])
        let waiting = waitForState("the song waits at 2 s for keys", timeout: 10) { !$0.pending.isEmpty && !$0.playing }
        XCTAssertEqual(waiting.hit, 0)
        XCTAssertEqual(waiting.wrong, 0)
        let other = wrongKeys(avoiding: waiting.pending, count: 1)
        XCTAssertEqual(other.count, 1)
        for midi in waiting.pending + other { tapKey(midi) }
        let tappedKeys = waitForState("the taps arrive") { $0.keyDowns >= waiting.keyDowns + waiting.pending.count + 1 }
        XCTAssertEqual(tappedKeys.hit, 0, "a key on a paused song must not hit")
        XCTAssertEqual(tappedKeys.wrong, 0, "a key on a paused song must not count wrong")
        assertStateStays("still nothing hit or wrong", for: 1) { $0.hit == 0 && $0.wrong == 0 && $0.pending == waiting.pending }

        app.buttons["play-pause"].tap()
        let playing = waitForState("the song plays") { $0.playing }
        for midi in waiting.pending { tapKey(midi) }
        let hit = waitForState("the keys hit once the song plays", timeout: 8) { $0.hit >= playing.hit + waiting.pending.count }
        XCTAssertEqual(hit.wrong, 0)
    }

    // MARK: Test 35

    func test35_changingTheWayToPlayWhilePausedSoundsNothing() {
        // The song stands at 2.0 s, where notes start. Listen would start them at once; paused, it must not.
        launch(["-paused", "-seek", "2"])
        waitForState("paused at 2 s") { !$0.playing && abs($0.songTime - 2) < 0.1 }
        chooseMode("listen")
        let listen = waitForState("the mode is Listen") { $0.mode == "listen" }
        XCTAssertEqual(listen.autoLit, 0, "a paused song must not light keys after the change. State: \(listen)")
        assertStateStays("nothing lights while paused", for: 2) { $0.mode == "listen" && $0.autoLit == 0 && !$0.playing }
    }

    // MARK: Test 36

    func test36_aRewindAtHalfSpeedLandsHalfASecondBefore() {
        launch(["-mode", "intime", "-seek", "3", "-speed", "0.5", "-rewind", "on", "-rewindmethod", "bar"])
        let start = state()
        XCTAssertEqual(start.mode, "intime")
        XCTAssertEqual(start.speed, 0.5, accuracy: 0.001)
        waitForState("the song plays", timeout: 8) { $0.playing && $0.songTime > 3.0 }
        for midi in [49, 51, 54] { tapKey(midi) }
        let again = waitForState("the song rewinds", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(again.wrong, 3)
        let landing = again.landing ?? .nan
        XCTAssertFalse(landing.isNaN, "no landing in the state. State: \(again)")
        XCTAssertNotNil(again.countdown, "no countdown after the rewind. State: \(again)")

        // One second of real time is half a song second: the song stands half a second before the
        // landing for the whole countdown, and the countdown never shows more than 3.
        var reads = 0
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            let now = state()
            guard let seconds = now.countdown else { break }
            reads += 1
            XCTAssertLessThanOrEqual(seconds, 3, "the countdown shows at most 3. State: \(now)")
            XCTAssertEqual(now.songTime, landing - 0.5, accuracy: 0.02, "the song must stand half a second before the landing. State: \(now)")
            XCTAssertEqual(now.wrong, 3, "nothing counts during the countdown. State: \(now)")
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }
        XCTAssertGreaterThan(reads, 5, "the countdown was not seen running")
        waitForState("the countdown is over", timeout: 6) { $0.countdown == nil }
        waitForState("the song runs on past the landing", timeout: 8) { $0.songTime > landing + 0.3 }
    }

    // MARK: Test 37

    func test37_leavingTheAppPausesTheSong() {
        launch(["-mode", "listen"])
        waitForState("the app plays the song", timeout: 10) { $0.playing && $0.autoLit > 0 }

        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.activate()
        let back = state()
        XCTAssertFalse(back.playing, "the song must be paused after the app came back. State: \(back)")
        XCTAssertEqual(back.autoLit, 0, "no key may stay lit after the app came back. State: \(back)")
        assertStateStays("the song stands still", for: 1) { $0["songTime"] == back["songTime"] && !$0.playing }

        app.buttons["play-pause"].tap()
        waitForState("the song runs again", timeout: 8) { $0.playing && $0.songTime > back.songTime + 0.2 }
    }
}
