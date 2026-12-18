import PianoCore
import UIKit
import XCTest

/// The app's `test-state` line (launch option `-uitest`), read into fields.
/// Example: `mode=wait hands=both speed=1.00 loop=- view=keys songTime=-2.00 playing=true ...`.
struct TestState: CustomStringConvertible {
    let raw: String
    private let fields: [String: String]

    init(_ raw: String) {
        self.raw = raw
        var fields: [String: String] = [:]
        for pair in raw.split(separator: " ") {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            fields[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
        }
        self.fields = fields
    }

    subscript(_ name: String) -> String { fields[name] ?? "" }

    var mode: String { self["mode"] }
    var hands: String { self["hands"] }
    var speed: Double { Double(self["speed"]) ?? .nan }
    var loop: String { self["loop"] }
    var view: String { self["view"] }
    var songTime: Double { Double(self["songTime"]) ?? .nan }
    var playing: Bool { self["playing"] == "true" }
    var waiting: Bool { self["waiting"] == "true" }
    var finished: Bool { self["finished"] == "true" }
    var wrong: Int { Int(self["wrong"]) ?? -1 }
    var hit: Int { Int(self["hit"]) ?? -1 }
    var missed: Int { Int(self["missed"]) ?? -1 }
    var keyDowns: Int { Int(self["keyDowns"]) ?? -1 }
    var pending: [Int] { self["pending"].split(separator: ",").compactMap { Int($0) } }
    var autoLit: Int { Int(self["autoLit"]) ?? -1 }
    /// The hands of the keys the app is sounding: "L", "R" or "L,R".
    var autoHands: String { self["autoHands"] }
    var wrongFlash: Int { Int(self["wrongFlash"]) ?? -1 }
    /// Red flashes started so far (one per wrong key).
    var flashes: Int { Int(self["flashes"]) ?? -1 }
    var letters: String { self["letters"] }
    var fingers: String { self["fingers"] }
    /// When finger numbers show: "off", "shifts" or "always".
    var fingerMode: String { self["fingerMode"] }
    /// Hit marks (sparks at the landing line) started so far.
    var sparks: Int { Int(self["sparks"]) ?? -1 }
    var sheet: String { self["sheet"] }
    var summary: String { self["summary"] }
    /// A finger is dragging through the song (falling notes or sheet music); the song is held still.
    var scrubbing: Bool { self["scrubbing"] == "1" }
    /// Rewind on mistakes: "on" or "off".
    var rewind: String { self["rewind"] }
    /// Where a rewind lands: "notes", "bar", "long" or "5s".
    var rewindMethod: String { self["rewindMethod"] }
    /// Sustain: "on" or "off".
    var sustain: String { self["sustain"] }
    /// Keys the app has ended but not yet let go of (Sustain); -1 when the state has no such field.
    var held: Int { Int(self["held"]) ?? -1 }
    /// Whole seconds left of the countdown after a rewind (3, 2 or 1); nil when none runs.
    var countdown: Int? { Int(self["countdown"]) }
    /// Rewinds so far.
    var rewinds: Int { Int(self["rewinds"]) ?? -1 }
    /// Where the last rewind landed, in song seconds (the song itself stands one run-up earlier);
    /// nil before any rewind.
    var landing: Double? { Double(self["landing"]) }
    /// What the microphone does: "none", "off", "piano", "asking", "listening", "denied" or "unavailable".
    var mic: String { self["mic"] }
    /// The keys the microphone was last told to expect, lowest first; empty for "-".
    var micExpected: [Int] { self["micExpected"].split(separator: ",").compactMap { Int($0) } }
    /// Key-downs that came from the microphone (under `-mic test`, on-screen keys while it listens).
    var micKeys: Int { Int(self["micKeys"]) ?? -1 }
    /// Right keys pressed before their note's hit window so far (early), and after it (late).
    var early: Int { Int(self["early"]) ?? -1 }
    var late: Int { Int(self["late"]) ?? -1 }
    /// Entries in the slip log of this run (wrong keys, missed notes, early and late keys).
    var slips: Int { Int(self["slips"]) ?? -1 }
    /// The newest timing label as `midi:text` without spaces (`62:late0.18s`, `60:missed`); "-" before any.
    var mark: String { self["mark"] }
    /// The message of the last rewind while it shows: "too-fast", "too-slow" or "-".
    var message: String { self["message"] }
    /// The end card's worst bars as `bar:count:kind` joined by commas (`3:4:late,5:1:missed`); "-" when none.
    var worst: String { self["worst"] }

    var description: String { raw }
}

/// Base class: launching the app, reading the test state, and tapping keys of the on-screen keyboard.
@MainActor
class PianoUITestCase: XCTestCase {
    /// Lead-in before the first note, in song seconds (`Settings.leadIn`).
    static let leadIn = 2.0

    private(set) var app = XCUIApplication()
    /// The song on screen, and its keyboard, for working out key positions and expected hits.
    private(set) var song: Song?
    private(set) var layout: KeyLayout?
    private var cachedKeyboardFrame: CGRect?

    // MARK: Launching

    /// Launches the app with `-uitest` plus `arguments`; `resetPrefs` adds `-resetprefs`.
    /// `song` (also passed as `-song`) is the song whose keyboard the key taps aim at.
    /// `orientation` is how the simulated device is held.
    @discardableResult
    func launch(
        song: String? = "demo-c-major",
        resetPrefs: Bool = true,
        orientation: UIDeviceOrientation = .landscapeLeft,
        autostart: Bool = true,
        _ arguments: [String] = []
    ) -> XCUIApplication {
        continueAfterFailure = false
        // The app is landscape only. With the simulated device left in portrait, element frames and
        // tap coordinates come in portrait coordinates, turned against the app's screen; the tests
        // that tap hold it in landscape.
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        var all = ["-uitest"]
        if resetPrefs { all.append("-resetprefs") }
        // The tests start the song without the Start button, except the test of that button.
        if autostart { all.append("-autostart") }
        if let song { all += ["-song", song] }
        all += arguments
        app.launchArguments = all
        app.launch()
        self.app = app
        cachedKeyboardFrame = nil
        self.song = song.flatMap { Self.loadSong($0) }
        layout = self.song.map { KeyLayout.fitting($0) }
        if song != nil {
            XCTAssertTrue(stateElement.waitForExistence(timeout: 15), "the practice screen did not open")
        }
        return app
    }

    /// A song file copied into the test bundle.
    static func loadSong(_ id: String) -> Song? {
        guard let url = Bundle(for: PianoUITestCase.self).url(forResource: id, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let song = try? Song.load(from: data) else {
            XCTFail("song file \(id).json is missing from the test bundle")
            return nil
        }
        return song
    }

    /// How many notes of key `midi` start at the step at `time` (both hands): what one press of it hits in Wait for me.
    func notesOf(_ midi: Int, atStep time: Double) -> Int {
        song?.notes.filter { $0.midi == midi && abs($0.start - time) <= 0.035 }.count ?? 0
    }

    /// Opens a song from the list (the list must be showing) and points key taps at its keyboard.
    func openSong(_ id: String) {
        let row = app.buttons["song-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(id)")
        row.tap()
        XCTAssertTrue(stateElement.waitForExistence(timeout: 15), "the practice screen did not open for \(id)")
        song = Self.loadSong(id)
        layout = song.map { KeyLayout.fitting($0) }
        cachedKeyboardFrame = nil
    }

    // MARK: Test state

    var stateElement: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "test-state").firstMatch
    }

    /// The test state now.
    func state(file: StaticString = #filePath, line: UInt = #line) -> TestState {
        guard let value = stateElement.value as? String else {
            XCTFail("the test-state element has no value", file: file, line: line)
            return TestState("")
        }
        return TestState(value)
    }

    /// Reads the test state until `condition` holds, for at most `timeout` seconds; fails the test when it never does.
    @discardableResult
    func waitForState(
        _ what: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: (TestState) -> Bool
    ) -> TestState {
        let deadline = Date().addingTimeInterval(timeout)
        var last = state(file: file, line: line)
        while !condition(last) {
            if Date() > deadline {
                XCTFail("timed out after \(timeout) s waiting for: \(what). Last state: \(last)", file: file, line: line)
                return last
            }
            // Let the app run a little before the next read.
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            last = state(file: file, line: line)
        }
        return last
    }

    /// Reads the test state for `duration` seconds and fails if `condition` stops holding at any read:
    /// for checking that something does not change.
    func assertStateStays(
        _ what: String,
        for duration: TimeInterval = 0.5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: (TestState) -> Bool
    ) {
        let deadline = Date().addingTimeInterval(duration)
        repeat {
            let now = state(file: file, line: line)
            guard condition(now) else {
                XCTFail("\(what) did not hold. State: \(now)", file: file, line: line)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        } while Date() < deadline
    }

    // MARK: Controls

    /// A side of a two-way switch of the top bar, by the switch's identifier and the side's label:
    /// `segment("display-picker", "Sheet")` is the button `display-sheet`. Tapping it switches.
    func segment(_ picker: String, _ label: String) -> XCUIElement {
        let name = picker.hasSuffix("-picker") ? String(picker.dropLast("-picker".count)) : picker
        return app.buttons["\(name)-\(label.lowercased())"]
    }

    var statusText: String {
        app.staticTexts["status"].label
    }

    /// Waits until the status text (top bar) satisfies `condition`.
    func waitForStatus(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: (String) -> Bool) {
        let status = app.staticTexts["status"]
        let deadline = Date().addingTimeInterval(timeout)
        var last = status.label
        while !condition(last) {
            if Date() > deadline {
                XCTFail("timed out after \(timeout) s waiting for status: \(what). Status reads \"\(last)\"", file: file, line: line)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            last = status.label
        }
    }

    /// Opens the dropdown `dropdown` (unless `option` is already showing) and taps its option `option`,
    /// for example `pick("mode-picker", "mode-listen")`.
    func pick(_ dropdown: String, _ option: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = app.buttons[option]
        if !item.exists { app.buttons[dropdown].tap() }
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(option) under \(dropdown)", file: file, line: line)
        item.tap()
    }

    /// Picks a way to play from the Way to play dropdown: "wait", "listen" or "intime".
    func chooseMode(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        pick("mode-picker", "mode-\(name)", file: file, line: line)
    }

    /// Picks the hands from the Hands dropdown: "both", "left" or "right".
    func chooseHands(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        pick("hands-picker", "hands-\(name)", file: file, line: line)
    }

    /// Opens the Practice panel unless it is open. It stays open until a tap outside it or another dropdown.
    func openPracticePanel(file: StaticString = #filePath, line: UInt = #line) {
        if !app.buttons["toggle-letters"].exists { app.buttons["practice-menu"].tap() }
        XCTAssertTrue(app.buttons["toggle-letters"].waitForExistence(timeout: 5), "the Practice panel did not open", file: file, line: line)
    }

    /// Taps a switch of the Practice panel (`toggle-letters` or `toggle-rewind`), opening the panel first.
    func tapPracticeSwitch(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        openPracticePanel(file: file, line: line)
        app.buttons[identifier].tap()
    }

    /// Picks when finger numbers show, in the Practice panel: "shifts", "always" or "off".
    func chooseFingers(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        openPracticePanel(file: file, line: line)
        pick("finger-mode", "fingers-\(name)", file: file, line: line)
    }

    /// Picks where a rewind lands, in the Practice panel: "notes", "bar", "long" or "5s". Rewind on
    /// mistakes must be on: the button is disabled while it is off.
    func chooseRewindMethod(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        openPracticePanel(file: file, line: line)
        pick("rewind-method", "rewind-\(name)", file: file, line: line)
    }

    /// Opens the loop steppers in the Practice panel, sets bars `from` to `to` and taps "Loop this section".
    /// The panel stays open afterwards.
    func setLoop(from: Int, to: Int, file: StaticString = #filePath, line: UInt = #line) {
        openPracticePanel(file: file, line: line)
        app.buttons["loop-button"].tap()
        // Each stepper is `<id>-down`, `<id>-value` (a text whose label is the bar) and `<id>-up`.
        func bar(_ stepper: String) -> Int {
            Int(app.staticTexts["\(stepper)-value"].label) ?? -1
        }
        func step(_ stepper: String, to target: Int) {
            var taps = 0
            while bar(stepper) != target, bar(stepper) > 0, taps < 40 {
                app.buttons["\(stepper)-\(bar(stepper) < target ? "up" : "down")"].tap()
                taps += 1
            }
            XCTAssertEqual(bar(stepper), target, "\(stepper) stepper", file: file, line: line)
        }
        XCTAssertTrue(app.staticTexts["loop-from-value"].waitForExistence(timeout: 5), "the loop steppers did not open", file: file, line: line)
        step("loop-from", to: from)
        step("loop-to", to: to)
        app.buttons["loop-on"].tap()
    }

    // MARK: Keyboard

    var keyboard: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "keyboard").firstMatch
    }

    var keyboardFrame: CGRect {
        if let cachedKeyboardFrame { return cachedKeyboardFrame }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "no keyboard element")
        let frame = keyboard.frame
        cachedKeyboardFrame = frame
        return frame
    }

    /// Where to touch a key, relative to the keyboard's top left corner: the middle of its width,
    /// low on a white key (below the black keys), halfway down a black key.
    func keyPoint(_ midi: Int) -> CGVector {
        guard let layout else {
            XCTFail("no song layout")
            return .zero
        }
        let frame = keyboardFrame
        let x = (layout.x(midi) + layout.width(midi) / 2) * frame.width
        let blackKeyHeightRatio = 0.62
        let y = layout.isBlack(midi) ? frame.height * blackKeyHeightRatio * 0.5 : frame.height * 0.85
        return CGVector(dx: x, dy: y)
    }

    func keyCoordinate(_ midi: Int) -> XCUICoordinate {
        keyboard.coordinate(withNormalizedOffset: .zero).withOffset(keyPoint(midi))
    }

    func tapKey(_ midi: Int) {
        keyCoordinate(midi).tap()
    }

    /// Waits until the song waits for keys, taps each of them once, and waits until the step is played.
    /// Returns the keys tapped.
    @discardableResult
    func playStep(file: StaticString = #filePath, line: UInt = #line) -> [Int] {
        let before = waitForState("the song waits for keys", timeout: 15, file: file, line: line) {
            ($0.waiting && !$0.pending.isEmpty) || $0.finished
        }
        if before.finished { return [] }
        let keys = before.pending
        for midi in keys { tapKey(midi) }
        waitForState("the step's \(keys.count) keys are hit", file: file, line: line) {
            $0.hit >= before.hit + keys.count
        }
        return keys
    }

    /// The first `count` of `candidates` that the song is not waiting for (not in `pending`): keys
    /// that count as wrong in Wait for me.
    func wrongKeys(avoiding pending: [Int], from candidates: [Int] = [60, 67, 69, 71, 72], count: Int = 3) -> [Int] {
        Array(candidates.filter { !pending.contains($0) }.prefix(count))
    }

    /// The song list is showing: every song row is there and the practice screen is gone.
    func assertSongListShowing(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.buttons["song-demo-c-major"].waitForExistence(timeout: 10), "the song list is not showing", file: file, line: line)
        XCTAssertFalse(stateElement.exists, "the practice screen is still there", file: file, line: line)
        XCTAssertEqual(app.state, .runningForeground, "the app is not running", file: file, line: line)
    }

    // MARK: Frames

    /// `frame` in the app's landscape coordinates. With the simulated device held in portrait,
    /// XCUITest reports frames in portrait coordinates, with the app's landscape screen turned inside them.
    func landscapeFrame(_ frame: CGRect) -> CGRect {
        let window = app.windows.firstMatch.frame
        guard window.width < window.height else { return frame }
        // Turned one way or the other: keep the turn that puts the element where it is in landscape
        // (for the keyboard: at the bottom).
        let turnedA = CGRect(x: frame.minY, y: window.width - frame.maxX, width: frame.height, height: frame.width)
        let turnedB = CGRect(x: window.height - frame.maxY, y: frame.minX, width: frame.height, height: frame.width)
        return turnedA.midY > turnedB.midY ? turnedA : turnedB
    }

    // MARK: Screenshots

    /// Saves a screenshot in the test result.
    func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension PianoUITestCase {
    /// The falling notes.
    var fallingNotes: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "falling-notes").firstMatch
    }

    /// Presses on `element` at `fraction` of its height (in the middle of its width) and drags
    /// `points` down (negative: up) before letting go.
    func dragVertically(_ element: XCUIElement, from fraction: CGFloat, by points: CGFloat) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fraction))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)))
    }
}
