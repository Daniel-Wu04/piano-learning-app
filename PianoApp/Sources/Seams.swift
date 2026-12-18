import Foundation

// Seams between the practice model and the outside world. The model talks to these two
// protocols only. The piano is connected through them: `MIDI/PianoConnection.swift` conforms
// to both `NoteOutput` and `KeyInput`, and the practice screen passes it to the model.

/// Where notes the app plays for the player go (the piano, through `MIDI/PianoConnection.swift`).
/// The model forwards `.autoOn` / `.autoOff` events here.
@MainActor
protocol NoteOutput: AnyObject {
    func noteOn(midi: Int, velocity: Int)
    func noteOff(midi: Int)
    func allNotesOff()
}

/// The output a `PracticeModel` uses when none is passed (no piano): it does nothing.
@MainActor
final class NullNoteOutput: NoteOutput {
    func noteOn(midi: Int, velocity: Int) {}
    func noteOff(midi: Int) {}
    func allNotesOff() {}
}

/// A key going down or up, by MIDI note number.
enum KeyEvent: Sendable, Equatable {
    case down(Int)
    case up(Int)
}

/// Something that delivers key presses to the practice model, always on the main actor.
@MainActor
protocol KeyInput: AnyObject {
    /// Starts delivering events to `handler`.
    func start(delivering handler: @escaping @MainActor (KeyEvent) -> Void)
    /// Stops delivering events.
    func stop()
}

/// The on-screen keyboard as a key input: its touch view calls `press` and `release`.
/// The piano (`MIDI/PianoConnection.swift`) is a second `KeyInput` next to it.
@MainActor
final class OnScreenKeyInput: KeyInput {
    private var handler: (@MainActor (KeyEvent) -> Void)?

    func start(delivering handler: @escaping @MainActor (KeyEvent) -> Void) {
        self.handler = handler
    }

    func stop() {
        handler = nil
    }

    func press(_ midi: Int) {
        handler?(.down(midi))
    }

    func release(_ midi: Int) {
        handler?(.up(midi))
    }
}
