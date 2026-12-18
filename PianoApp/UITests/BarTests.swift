import XCTest

/// Tests 18 to 21: the top bar's speed popover, the finger settings, how dropdowns open and close,
/// and the bar's touch targets.
@MainActor
final class BarTests: PianoUITestCase {
    private var progressStrip: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "progress-strip").firstMatch
    }

    // MARK: Test 18

    func test18_speedSliderAndPresets() {
        launch(["-paused"])
        let value = app.buttons["speed-value"]
        XCTAssertEqual(value.label, "100%")
        value.tap()
        let slider = app.sliders["speed-slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "the speed popover did not open")
        XCTAssertTrue(app.buttons["speed-preset-100"].isSelected, "at full speed 100% is the selected preset")

        app.buttons["speed-preset-60"].tap()
        waitForState("preset 60 gives 0.60") { abs($0.speed - 0.6) < 0.001 }
        XCTAssertEqual(value.label, "60%")
        XCTAssertTrue(app.buttons["speed-preset-60"].isSelected, "the preset equal to the speed is selected")
        XCTAssertFalse(app.buttons["speed-preset-100"].isSelected, "only the preset equal to the speed is selected")
        XCTAssertTrue(slider.exists, "the popover stays open after a preset")

        slider.adjust(toNormalizedSliderPosition: 1)
        waitForState("the slider at its far right gives 1.50") { abs($0.speed - 1.5) < 0.001 }
        XCTAssertEqual(value.label, "150%")
        XCTAssertTrue(slider.exists, "the popover stays open while the slider is used")
        for preset in [40, 60, 80, 100, 120, 140] {
            XCTAssertFalse(app.buttons["speed-preset-\(preset)"].isSelected, "no preset is 150%, yet \(preset)% is selected")
        }

        app.buttons["speed-down"].tap()
        waitForState("speed-down after 1.50 gives 1.45") { abs($0.speed - 1.45) < 0.001 }
        XCTAssertEqual(value.label, "145%")

        app.buttons["speed-preset-140"].tap()
        waitForState("preset 140 gives 1.40") { abs($0.speed - 1.4) < 0.001 }
        XCTAssertTrue(app.buttons["speed-preset-140"].isSelected, "the preset equal to the speed is selected")
        XCTAssertTrue(slider.exists, "the popover stays open after a preset")
    }

    // MARK: Test 19

    func test19_fingerSettings() {
        launch(["-paused"])
        let start = state()
        XCTAssertEqual(start.fingerMode, "shifts", "finger numbers show at hand shifts after a reset")
        XCTAssertEqual(start.fingers, "on")
        openPracticePanel()
        XCTAssertEqual(app.buttons["finger-mode"].label, "At hand shifts")

        chooseFingers("always")
        let always = waitForState("finger numbers always") { $0.fingerMode == "always" }
        XCTAssertEqual(always.fingers, "on")
        XCTAssertEqual(app.buttons["finger-mode"].label, "Always")

        chooseFingers("off")
        let off = waitForState("finger numbers off") { $0.fingerMode == "off" }
        XCTAssertEqual(off.fingers, "off")
        XCTAssertEqual(app.buttons["finger-mode"].label, "Off")

        app.terminate()
        launch(resetPrefs: false, ["-paused"])
        let restored = state()
        XCTAssertEqual(restored.fingerMode, "off", "the finger setting is remembered")
        XCTAssertEqual(restored.fingers, "off")
    }

    // MARK: Test 20

    func test20_dropdowns() {
        launch(["-paused"])
        let waitOption = app.buttons["mode-wait"]
        let bothOption = app.buttons["hands-both"]

        // One dropdown at a time: opening Hands closes Way to play.
        app.buttons["mode-picker"].tap()
        XCTAssertTrue(waitOption.waitForExistence(timeout: 5), "the Way to play menu did not open")
        app.buttons["hands-picker"].tap()
        XCTAssertTrue(bothOption.waitForExistence(timeout: 5), "the Hands menu did not open")
        XCTAssertFalse(waitOption.exists, "opening Hands must close Way to play")

        // A tap on the falling notes only closes it: the song does not move and no key is pressed.
        let before = state()
        fallingNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(bothOption.waitForNonExistence(timeout: 5), "a tap on the notes did not close the Hands menu")
        let afterNotes = state()
        XCTAssertEqual(afterNotes["songTime"], before["songTime"], "a tap that closes a dropdown must not move the song")
        XCTAssertEqual(afterNotes.keyDowns, before.keyDowns, "a tap that closes a dropdown must not press a key")
        XCTAssertFalse(afterNotes.scrubbing)

        // The same for a tap on the progress strip (which would jump) and on a key (which would press it).
        // The strip is tapped at 30 %, left of the Practice panel, which hangs over its right part.
        openPracticePanel()
        progressStrip.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["toggle-letters"].waitForNonExistence(timeout: 5), "a tap on the strip did not close the Practice panel")
        XCTAssertEqual(state()["songTime"], before["songTime"], "a tap on the strip that closes a dropdown must not jump")
        app.buttons["speed-value"].tap()
        XCTAssertTrue(app.sliders["speed-slider"].waitForExistence(timeout: 5), "the speed popover did not open")
        tapKey(60)
        XCTAssertTrue(app.sliders["speed-slider"].waitForNonExistence(timeout: 5), "a tap on a key did not close the speed popover")
        assertStateStays("a tap on a key that closes a dropdown presses nothing") { $0.keyDowns == before.keyDowns }

        // Picking a way to play sets it and closes the menu.
        app.buttons["mode-picker"].tap()
        let listen = app.buttons["mode-listen"]
        XCTAssertTrue(listen.waitForExistence(timeout: 5), "the Way to play menu did not open")
        listen.tap()
        waitForState("mode is Listen") { $0.mode == "listen" }
        XCTAssertTrue(listen.waitForNonExistence(timeout: 5), "picking Listen must close the menu")
        XCTAssertEqual(app.buttons["mode-picker"].label, "Listen")
    }

    // MARK: Test 21

    func test21_touchTargets() {
        launch(["-paused"])
        let identifiers = [
            "back", "restart", "play-pause", "speed-down", "speed-value", "speed-up",
            "display-keys", "display-sheet", "mode-picker", "hands-picker", "practice-menu",
        ]
        let window = app.windows.firstMatch.frame
        let screen = CGRect(x: 0, y: 0, width: max(window.width, window.height), height: min(window.width, window.height))
        var frames: [(String, CGRect)] = []
        for identifier in identifiers {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(identifier) in the top bar")
            let frame = landscapeFrame(button.frame)
            frames.append((identifier, frame))
            XCTAssertGreaterThanOrEqual(frame.height, 44, "\(identifier) is too short: \(frame)")
            XCTAssertGreaterThanOrEqual(frame.width, 44, "\(identifier) is too narrow: \(frame)")
            XCTAssertTrue(screen.contains(frame), "\(identifier) is not inside the screen \(screen): \(frame)")
        }
        print("Top bar frames:\n" + frames.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
        for (index, (first, a)) in frames.enumerated() {
            for (second, b) in frames[(index + 1)...] {
                let overlap = a.intersection(b)
                let overlaps = !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
                XCTAssertFalse(overlaps, "\(first) \(a) overlaps \(second) \(b)")
            }
        }
    }
}
