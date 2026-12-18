import PianoCore
import XCTest

/// Tests 41 to 44: the right key at the wrong moment. A right key pressed outside its note's hit window
/// is early or late (an amber flash and a label saying how much), not wrong; a rewind that timing caused
/// says "Too fast" or "Too slow"; the end card lists the bars with the most slips and loops one of them.
///
/// A tap takes 0.3 to 1 s to arrive, so the timed tests play the demo at a quarter speed: the 0.15 s
/// hit window and the 0.6 s early / late window then last 0.6 and 2.4 real seconds.
@MainActor
final class TimingTests: PianoUITestCase {
    private static let quarterSpeed = 0.25
    /// The state shows song time to two decimals, and a label rounds to two decimals: the slack, in
    /// real seconds at a quarter speed, when a label's number is checked against song times read
    /// before and after the tap.
    private static let labelSlack = 0.03

    /// The "Too fast" / "Too slow" message after a rewind.
    private var rewindMessage: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "rewind-message").firstMatch
    }

    /// The number of a mark such as `74:late0.31s` (real seconds); nil unless it reads `<midi>:<word><number>s`.
    private func markSeconds(_ mark: String, midi: Int, word: String) -> Double? {
        let prefix = "\(midi):\(word)"
        guard mark.hasPrefix(prefix), mark.hasSuffix("s") else { return nil }
        return Double(mark.dropFirst(prefix.count).dropLast())
    }

    /// With `-hands right -autohit-skip 4` in Play in time, the notes autohit leaves to the player: every
    /// 4th right-hand note, counted from the right hand's first (65 at 1.5, 72 at 3.5, 79 at 5.5, 83 at
    /// 7.5, 76 at 9.5, 69 at 11.5, 62 at 13.5), from `time` on. Autohit hits every other right-hand note,
    /// so these are the only notes that can be missed, and the only ones with a label, two song seconds
    /// apart; and each of their keys is pressed by autohit at least a second away from them, so a press
    /// of that key near one of them can only be early or late for it.
    private func notesLeftToThePlayer(from time: Double) -> [Note] {
        guard let song else { return [] }
        let right = song.notes.filter { $0.hand == .right }
        return right.enumerated().filter { ($0.offset + 1) % 4 == 0 && $0.element.start >= time }.map(\.element)
    }

    // MARK: Test 41

    func test41_aLateRightKeyIsLateNotWrong() {
        // Play in time, right hand, from 2.0 s (the launch takes about a song second at this speed), with
        // autohit playing all but the notes left to the player (`notesLeftToThePlayer`): 72 at 3.5 s is
        // the first. When the Mac is slow and the state is read too late for one, the next is used.
        launch(["-mode", "intime", "-hands", "right", "-speed", "0.25", "-seek", "2", "-autohit", "-autohit-skip", "4"])
        _ = keyboardFrame // found now, so the timed tap does not spend a second looking for it
        var tapped: (note: Note, before: TestState)?
        for note in notesLeftToThePlayer(from: 2.0) {
            // Tapped 0.17 to 0.22 song seconds after the note's start, the tap arrives 0.22 to 0.595 s late
            // when it takes 0.2 to 1.5 real seconds: outside the 0.15 s hit window, inside the 0.6 s
            // late window.
            let before = waitForState("\(note.midi) at \(note.start) is past its hit window", timeout: 20) {
                $0.songTime >= note.start + 0.17 || $0.finished
            }
            guard !before.finished else { break }
            guard before.songTime < note.start + 0.22 else {
                NSLog("timing test: state read at %.2f, too late to tap %d at %.2f; trying the next note", before.songTime, note.midi, note.start)
                continue
            }
            tapKey(note.midi)
            tapped = (note, before)
            break
        }
        guard let (note, before) = tapped else { return XCTFail("the state was never read in time to tap") }
        let after = waitForState("the tap arrives", timeout: 5) { $0.keyDowns >= before.keyDowns + 1 }

        XCTAssertEqual(after.late, 1, "the right key after its hit window is late. State: \(after)")
        XCTAssertEqual(after.early, 0)
        XCTAssertEqual(after.wrong, 0, "a late right key is not a wrong key. State: \(after)")
        XCTAssertEqual(after.flashes, before.flashes, "a late key must not flash red. State: \(after)")
        // Every unplayed note is one slip, and the tapped one is among them: its "missed" became "late".
        XCTAssertEqual(after.slips, after.missed, "the late note counts once, not as missed and late. State: \(after)")
        XCTAssertGreaterThanOrEqual(after.slips, 1, "State: \(after)")

        // The label says how late in real seconds: the song time of the press over the speed. The press
        // came between the two reads of the state.
        guard let seconds = markSeconds(after.mark, midi: note.midi, word: "late") else {
            return XCTFail("the mark does not read \(note.midi):late…s. State: \(after)")
        }
        let lowest = (before.songTime - note.start) / Self.quarterSpeed - Self.labelSlack
        let highest = (after.songTime - note.start) / Self.quarterSpeed + Self.labelSlack
        XCTAssertGreaterThanOrEqual(seconds, lowest, "the label's number is below the song time read before the tap. State: \(after)")
        XCTAssertLessThanOrEqual(seconds, highest, "the label's number is above the song time read after the tap. State: \(after)")
    }

    // MARK: Test 42

    func test42_anEarlyRightKeyIsEarlyAndCanStillBeHit() {
        // Play in time, right hand, from 3.6 s (just after 72 at 3.5), with autohit playing all but the
        // notes left to the player (`notesLeftToThePlayer`): 79 at 5.5 s is the first. A tap takes 0.2 to
        // over 1.2 real seconds on a busy Mac, more than the hit window is wide (1.2 s at this speed), so
        // when the state is read too late for a tap, or a tap lands outside the window it was aimed at,
        // the next note is used. Whenever a tap lands, it is never wrong and never flashes red.
        launch(["-mode", "intime", "-hands", "right", "-speed", "0.25", "-seek", "3.6", "-autohit", "-autohit-skip", "4"])
        _ = keyboardFrame // found now, so the timed tap does not spend a second looking for it
        for note in notesLeftToThePlayer(from: 3.6) {
            // Tapped 0.55 to 0.5 song seconds before the note, the tap arrives 0.5 to 0.125 s early when it
            // takes 0.2 to 1.5 real seconds.
            let before = waitForState("0.55 s before \(note.midi) at \(note.start)", timeout: 20) {
                $0.songTime >= note.start - 0.55 || $0.finished
            }
            guard !before.finished else { break }
            guard before.songTime < note.start - 0.5 else {
                NSLog("timing test: state read at %.2f, too late to tap %d early; trying the next note", before.songTime, note.midi)
                continue
            }
            tapKey(note.midi)
            let early = waitForState("the tap arrives", timeout: 5) { $0.keyDowns >= before.keyDowns + 1 }
            XCTAssertEqual(early.wrong, 0, "a right key is not a wrong key. Before: \(before). Now: \(early)")
            XCTAssertEqual(early.flashes, before.flashes, "a right key must not flash red. State: \(early)")
            guard early.early == before.early + 1 else {
                NSLog("timing test: the early tap of %d landed in or after its hit window; trying the next note. State: %@", note.midi, early.raw)
                continue
            }
            XCTAssertEqual(early.late, before.late, "State: \(early)")
            guard let seconds = markSeconds(early.mark, midi: note.midi, word: "early") else {
                return XCTFail("the mark does not read \(note.midi):early…s. State: \(early)")
            }
            let lowest = (note.start - early.songTime) / Self.quarterSpeed - Self.labelSlack
            let highest = (note.start - before.songTime) / Self.quarterSpeed + Self.labelSlack
            XCTAssertGreaterThanOrEqual(seconds, lowest, "the label's number is below the song time read after the tap. State: \(early)")
            XCTAssertLessThanOrEqual(seconds, highest, "the label's number is above the song time read before the tap. State: \(early)")

            // The same key in time hits the note: tapped 0.17 to 0.12 s before it, the tap arrives between
            // 0.12 s early and 0.13 s late when it takes 0.2 to 1 real second.
            let ready = waitForState("0.17 s before \(note.midi)", timeout: 10) { $0.songTime >= note.start - 0.17 }
            guard ready.songTime < note.start - 0.12 else {
                NSLog("timing test: state read at %.2f, too late to tap %d in time; trying the next note", ready.songTime, note.midi)
                continue
            }
            tapKey(note.midi)
            let hit = waitForState("the second tap arrives", timeout: 5) { $0.keyDowns >= ready.keyDowns + 1 }
            XCTAssertEqual(hit.wrong, 0, "a right key is not a wrong key. Before: \(ready). Now: \(hit)")
            XCTAssertEqual(hit.flashes, ready.flashes, "a right key must not flash red. State: \(hit)")
            guard hit.early == ready.early, hit.late == ready.late else {
                NSLog("timing test: the tap in time of %d landed outside its hit window; trying the next note. State: %@", note.midi, hit.raw)
                continue
            }
            XCTAssertGreaterThanOrEqual(hit.hit, ready.hit + 1, "the note is hit by the tap in time. State: \(hit)")
            // Past its hit window the note is not missed: it was hit.
            let past = waitForState("the hit window is over", timeout: 5) { $0.songTime > note.start + 0.2 }
            XCTAssertEqual(past.missed, ready.missed, "\(note.midi) was missed after all. State: \(past)")
            return
        }
        XCTFail("no pair of taps landed where it was aimed, early then in time, in the whole song")
    }

    // MARK: Test 43

    /// A key of `notes` that a tap made at song time `now` finds early or late however long the tap takes
    /// to arrive (0.2 to 1.2 real seconds: 0.05 to 0.3 song seconds at a quarter speed), with 0.02 song
    /// seconds to spare at each edge of the windows. A late key when there is one.
    private func offTimeKey(at now: Double, in notes: [Note]) -> (midi: Int, late: Bool)? {
        let earliest = now + 0.05
        let latest = now + 0.3
        if let late = notes.first(where: { earliest > $0.start + 0.17 && latest <= $0.start + 0.58 }) {
            return (late.midi, true)
        }
        if let early = notes.first(where: { earliest >= $0.start - 0.58 && latest < $0.start - 0.17 }) {
            return (early.midi, false)
        }
        return nil
    }

    func test43_aRewindCausedByTimingSaysSo() {
        // Play in time, right hand, Rewind on, from 2.0 s. From 2.0 to 5.5 s the right hand plays
        // 67 69 71 72 74 76 77 79, half a second apart, and none of these keys comes back before 8.5 s:
        // a key among them is early or late for one note only.
        launch(["-mode", "intime", "-hands", "right", "-speed", "0.25", "-rewind", "on", "-seek", "2"])
        _ = keyboardFrame // found now, so the first tap does not spend a second looking for it
        guard let notes = song?.notes.filter({ $0.hand == .right && $0.start >= 2.0 && $0.start <= 5.5 }) else {
            return XCTFail("no song")
        }
        waitForState("the song plays from 2 s", timeout: 10) { $0.playing && $0.songTime >= 2.0 }
        // Three off-time keys, each tapped as soon as one is sure to arrive off time.
        var taps: [(midi: Int, late: Bool)] = []
        let start = Date()
        var tapTimes: [TimeInterval] = []
        while taps.count < 3, Date().timeIntervalSince(start) < 15 {
            let now = state()
            guard now.rewinds == 0 else { break }
            if let key = offTimeKey(at: now.songTime, in: notes) {
                tapKey(key.midi)
                taps.append(key)
                tapTimes.append(Date().timeIntervalSince(start))
            } else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            }
        }
        NSLog("timing test: off-time taps %@ at %@ s",
              taps.map { "\($0.midi)\($0.late ? "late" : "early")" }.joined(separator: ","),
              tapTimes.map { String(format: "%.2f", $0) }.joined(separator: ", "))
        XCTAssertEqual(taps.count, 3)

        let rewound = waitForState("three off-time keys rewind the song", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(rewound.wrong, 0, "State: \(rewound)")
        XCTAssertEqual(rewound.early + rewound.late, 3, "each tap was early or late. State: \(rewound)")
        let expected = rewound.late > rewound.early ? "too-slow" : "too-fast"
        XCTAssertEqual(rewound.message, expected, "more late keys say too slow, more early ones too fast. State: \(rewound)")
        XCTAssertTrue(rewindMessage.exists, "the message is not on the screen. State: \(rewound)")
        XCTAssertEqual(rewindMessage.label, expected == "too-slow" ? "Too slow" : "Too fast")

        // Three keys in no note of the demo (49, 51, 54): a rewind, and nothing about timing.
        launch(["-mode", "intime", "-rewind", "on", "-seek", "3"])
        waitForState("the song plays", timeout: 8) { $0.playing && $0.songTime > 3.0 }
        for midi in [49, 51, 54] { tapKey(midi) }
        let wrong = waitForState("three wrong keys rewind the song", timeout: 5) { $0.rewinds == 1 }
        XCTAssertEqual(wrong.wrong, 3)
        XCTAssertEqual(wrong.message, "-", "wrong keys say nothing about timing. State: \(wrong)")
        XCTAssertFalse(rewindMessage.exists, "a message after a rewind of wrong keys")
    }

    // MARK: Test 44

    func test44_theEndCardShowsWhere() {
        // Play in time, both hands, from 6.0 s to the end, with -autohit pressing every note at its start
        // except every 6th player note counted from the song's first: those are missed, and they are
        // the only slips. A quarter speed gives Loop it's check 1.6 s before the loop's first skipped
        // note (at the bar's start) is missed again.
        launch(["-mode", "intime", "-speed", "0.25", "-seek", "6", "-autohit", "-autohit-skip", "6"])
        guard let song else { return XCTFail("no song") }
        // Both hands play, so every note is a player note; the ones before 6.0 s are never played.
        let skipped = song.notes.enumerated()
            .filter { ($0.offset + 1) % 6 == 0 && $0.element.start >= 6.0 }
            .map(\.element)
        var slipsByBar: [Int: Int] = [:]
        for note in skipped {
            let bar = max((song.bars.lastIndex { $0 <= note.start } ?? -1) + 1, 1)
            slipsByBar[bar, default: 0] += 1
        }
        let worst = slipsByBar.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3)
        let expected = worst.map { "\($0.key):\($0.value):missed" }.joined(separator: ",")
        // 84 at 7.0 (bar 4), 79 at 8.5 (bar 5), 74 at 10.0 and 69 at 11.5 (bar 6), 64 at 13.0 (bar 7):
        // bar 6 comes first with two, then the earliest two of the bars with one.
        XCTAssertEqual(expected, "6:2:missed,4:1:missed,5:1:missed", "the demo song changed")

        let done = waitForState("the song ends", timeout: 60) { $0.finished }
        XCTAssertEqual(done.worst, expected, "State: \(done)")
        XCTAssertEqual(done.slips, skipped.count, "State: \(done)")
        for (bar, count) in worst {
            let row = app.staticTexts["summary-bar-\(bar)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no row for bar \(bar)")
            XCTAssertEqual(row.label, "Bar \(bar) · \(count) \(count == 1 ? "slip" : "slips") · mostly missed")
            XCTAssertTrue(app.buttons["summary-loop-\(bar)"].exists, "no Loop it for bar \(bar)")
        }
        XCTAssertFalse(app.staticTexts["summary-bar-7"].exists, "at most three rows")
        attachScreenshot("end card with the worst bars")

        guard let first = worst.first?.key else { return XCTFail("no worst bar") }
        app.buttons["summary-loop-\(first)"].tap()
        let looped = waitForState("bar \(first) loops", timeout: 5) { $0.loop == "\(first):\(first)" }
        XCTAssertEqual(looped.slips, 0, "Loop it starts a new slip log. State: \(looped)")
        XCTAssertEqual(looped.summary, "none", "State: \(looped)")
        let card = app.descendants(matching: .any).matching(identifier: "summary-card").firstMatch
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "the end card is still there")
        // The song plays the loop: it runs from the run-up into the bar.
        waitForState("the loop plays into bar \(first)", timeout: 10) { $0.playing && $0.songTime > song.bars[first - 1] }
    }
}
