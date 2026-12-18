import Foundation
import PianoCore

/// A section of a song as bar numbers (1-based, both included): bar `i` runs from
/// `song.bars[i - 1]` to `song.bars[i]`.
struct LoopBars: Sendable, Equatable {
    var from: Int
    var to: Int
}

/// Process arguments that let a script drive the app, for example
/// `xcrun simctl launch <device> app.pianolearning.ipad -song demo-c-major -seek 1.2 -paused`.
/// Choices made here win over the remembered ones for that launch and are never saved.
struct LaunchOptions: Sendable, Equatable {
    /// `-song <file name without .json>`: open that song directly.
    var song: String?
    /// `-seek <seconds>`: set the song time when practice opens.
    var seek: Double?
    /// `-paused`: practice opens paused.
    var paused = false
    /// `-autostart`: the song starts as soon as practice opens, without the Start button.
    var autostart = false
    /// `-autohit`: the model presses by itself. In Wait for me it presses every pending key as soon as
    /// the song waits; in Play in time it presses each player note at its exact start time.
    var autohit = false
    /// `-midilog`: log every key event received from the piano and every note sent to it
    /// (subsystem `app.pianolearning.ipad`, category `midi`).
    var midilog = false
    /// `-mode wait|listen|intime|pace`: the way to play.
    var mode: PlayMode?
    /// `-hands both|left|right`: which hand the player plays.
    var hands: HandSelection?
    /// `-speed <0.25...1.5>`: playback speed (the engine clamps it).
    var speed: Double?
    /// `-loop <fromBar>:<toBar>`: loop that section (bar numbers, 1-based).
    var loop: LoopBars?
    /// `-letters on|off`: show or hide the letters on falling notes.
    var letters: Bool?
    /// `-fingers off|shifts|always`: when finger numbers show on notes and keys (`on` means always).
    var fingers: FingerDisplay?
    /// `-rewind on|off`: rewind after three wrong keys in three seconds (Wait for me and Play in time).
    var rewind: Bool?
    /// `-rewindmethod notes|bar|long|5s`: where a rewind lands. An unknown name is ignored.
    var rewindMethod: RewindMethod?
    /// `-sustain on|off`: hold the keys the app plays until the next bar line, or let go of each at the
    /// end of its note.
    var sustain: Bool?
    /// `-autohit-skip <n>`: with `-autohit` in Play in time, leave out every n-th player note.
    var autohitSkip: Int?
    /// `-view keys|sheet`: show the falling notes or the sheet music (a song without sheet files
    /// stays on the keys). Not saved.
    var view: NotesDisplay?
    /// `-uitest`: the practice screen exposes the `test-state` accessibility element the UI tests read.
    var uitest = false
    /// `-resetprefs` (only together with `-uitest`): forget every saved choice at launch.
    var resetPrefs = false
    /// `-open speed|mode|hands|practice`: the practice screen starts with that dropdown of the top
    /// bar open (for screenshots of an open dropdown). Any other value opens nothing.
    var open: String?
    /// `-mic on|off`: the Microphone switch for this launch (not saved). Under `-uitest` the app makes
    /// a microphone only with `-mic on` (its permission question would block the tap tests).
    var mic: Bool?
    /// `-mic test`: the test microphone. No audio and no permission; the switch is the saved one, and
    /// while the microphone is wanted every on-screen key counts as heard by it.
    var micTest = false
    /// `-miclog`: one log line per key the microphone hears (subsystem `app.pianolearning.ipad`,
    /// category `mic`), and every `mic:` line also to standard error.
    var miclog = false

    init(
        song: String? = nil,
        seek: Double? = nil,
        paused: Bool = false,
        autohit: Bool = false,
        midilog: Bool = false,
        mode: PlayMode? = nil,
        hands: HandSelection? = nil,
        speed: Double? = nil,
        loop: LoopBars? = nil,
        letters: Bool? = nil,
        fingers: FingerDisplay? = nil,
        rewind: Bool? = nil,
        rewindMethod: RewindMethod? = nil,
        sustain: Bool? = nil,
        autohitSkip: Int? = nil,
        view: NotesDisplay? = nil,
        uitest: Bool = false,
        resetPrefs: Bool = false,
        open: String? = nil,
        mic: Bool? = nil,
        micTest: Bool = false,
        miclog: Bool = false
    ) {
        self.song = song
        self.seek = seek
        self.paused = paused
        self.autohit = autohit
        self.midilog = midilog
        self.mode = mode
        self.hands = hands
        self.speed = speed
        self.loop = loop
        self.letters = letters
        self.fingers = fingers
        self.rewind = rewind
        self.rewindMethod = rewindMethod
        self.sustain = sustain
        self.autohitSkip = autohitSkip
        self.view = view
        self.uitest = uitest
        self.resetPrefs = resetPrefs
        self.open = open
        self.mic = mic
        self.micTest = micTest
        self.miclog = miclog
    }

    init(arguments: [String]) {
        var options = LaunchOptions()
        var index = 0
        /// The value after the option at `index`, when there is one.
        func value() -> String? {
            index + 1 < arguments.count ? arguments[index + 1] : nil
        }
        while index < arguments.count {
            switch arguments[index] {
            case "-song":
                if let text = value() {
                    options.song = text
                    index += 1
                }
            case "-seek":
                if let text = value() {
                    options.seek = Double(text)
                    index += 1
                }
            case "-paused":
                options.paused = true
            case "-autohit":
                options.autohit = true
            case "-autostart":
                options.autostart = true
            case "-midilog":
                options.midilog = true
            case "-uitest":
                options.uitest = true
            case "-resetprefs":
                options.resetPrefs = true
            case "-mode":
                if let text = value() {
                    options.mode = PlayMode(name: text)
                    index += 1
                }
            case "-hands":
                if let text = value() {
                    options.hands = HandSelection(name: text)
                    index += 1
                }
            case "-speed":
                if let text = value() {
                    options.speed = Double(text)
                    index += 1
                }
            case "-loop":
                if let text = value() {
                    options.loop = LoopBars(text: text)
                    index += 1
                }
            case "-letters":
                if let text = value() {
                    options.letters = Self.onOff(text)
                    index += 1
                }
            case "-fingers":
                if let text = value() {
                    options.fingers = text.lowercased() == "on" ? .always : FingerDisplay(rawValue: text.lowercased())
                    index += 1
                }
            case "-rewind":
                if let text = value() {
                    options.rewind = Self.onOff(text)
                    index += 1
                }
            case "-rewindmethod":
                if let text = value() {
                    options.rewindMethod = RewindMethod(rawValue: text.lowercased())
                    index += 1
                }
            case "-sustain":
                if let text = value() {
                    options.sustain = Self.onOff(text)
                    index += 1
                }
            case "-autohit-skip":
                if let text = value() {
                    options.autohitSkip = Int(text).flatMap { $0 >= 1 ? $0 : nil }
                    index += 1
                }
            case "-view":
                if let text = value() {
                    options.view = NotesDisplay(name: text)
                    index += 1
                }
            case "-open":
                if let text = value() {
                    options.open = text.lowercased()
                    index += 1
                }
            case "-mic":
                if let text = value() {
                    if text.lowercased() == "test" {
                        options.micTest = true
                    } else {
                        options.mic = Self.onOff(text)
                    }
                    index += 1
                }
            case "-miclog":
                options.miclog = true
            default:
                break
            }
            index += 1
        }
        self = options
    }

    private static func onOff(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    /// The options this process was launched with.
    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
}
