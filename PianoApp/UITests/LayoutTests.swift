import XCTest

/// Test 13: the practice screen sits in the same place on every launch, however the device is held.
///
/// iPadOS gave the window a 10 pt top safe-area inset when it turned this landscape-only app from a
/// device held in portrait, and none when the device was held in landscape; the screen moved by that.
/// Each launch here measures the keyboard, then sends the app to the home screen, turns the device
/// and brings the app back (the way the shift showed up under XCUITest), and measures again.
@MainActor
final class LayoutTests: PianoUITestCase {
    func test13_keyboardFrameSameAcrossRelaunches() {
        let runs: [(held: UIDeviceOrientation, turnedTo: UIDeviceOrientation, arguments: [String])] = [
            (.landscapeLeft, .portrait, []),
            (.portrait, .landscapeRight, []),
            (.landscapeRight, .portrait, ["-view", "sheet"]),
            (.portrait, .landscapeLeft, ["-view", "sheet"]),
            (.landscapeLeft, .portrait, []),
        ]
        var measured: [(String, CGRect)] = []
        for (index, run) in runs.enumerated() {
            launch(orientation: run.held, ["-paused"] + run.arguments)
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            measured.append(("launch \(index + 1) held \(run.held.rawValue) \(run.arguments)", landscapeFrame(keyboard.frame)))

            XCUIDevice.shared.press(.home)
            XCUIDevice.shared.orientation = run.turnedTo
            app.activate()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            XCTAssertTrue(stateElement.waitForExistence(timeout: 10))
            measured.append(("launch \(index + 1) back after turning to \(run.turnedTo.rawValue)", landscapeFrame(keyboard.frame)))
        }
        XCUIDevice.shared.orientation = .landscapeLeft

        let report = measured.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        print("Keyboard frames:\n\(report)")
        let first = measured[0].1
        XCTAssertGreaterThan(first.height, 100, "the keyboard should be measured")
        for (name, frame) in measured {
            XCTAssertEqual(frame, first, "keyboard frame differs at \(name).\nAll frames:\n\(report)")
        }
    }
}
