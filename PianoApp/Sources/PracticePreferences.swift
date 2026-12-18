import Foundation
import PianoCore

// MARK: - Names

extension PlayMode {
    /// The four ways to play, in the order the picker shows them.
    static let choices: [PlayMode] = [.wait, .listen, .inTime, .pace]

    /// The short name used in launch options, saved choices and log lines.
    var name: String {
        switch self {
        case .wait: return "wait"
        case .listen: return "listen"
        case .inTime: return "intime"
        case .pace: return "pace"
        }
    }

    /// The label on the mode picker.
    var label: String {
        switch self {
        case .wait: return "Wait for me"
        case .listen: return "Listen"
        case .inTime: return "Play in time"
        case .pace: return "My pace"
        }
    }

    init?(name: String) {
        guard let found = Self.choices.first(where: { $0.name == name }) else { return nil }
        self = found
    }
}

extension HandSelection {
    /// The three hand choices, in the order the picker shows them.
    static let choices: [HandSelection] = [.both, .left, .right]

    var name: String {
        switch self {
        case .both: return "both"
        case .left: return "left"
        case .right: return "right"
        }
    }

    /// The label on the hands dropdown and its options.
    var label: String {
        switch self {
        case .both: return "Both hands"
        case .left: return "Left hand"
        case .right: return "Right hand"
        }
    }

    init?(name: String) {
        guard let found = Self.choices.first(where: { $0.name == name }) else { return nil }
        self = found
    }
}

/// What the area above the keyboard shows: the falling notes or the sheet music.
enum NotesDisplay: Sendable, Equatable {
    case keys
    case sheet
}

extension NotesDisplay {
    /// The two views, in the order the switch shows them.
    static let choices: [NotesDisplay] = [.keys, .sheet]

    /// The short name used in launch options (`-view keys|sheet`) and saved choices.
    var name: String {
        switch self {
        case .keys: return "keys"
        case .sheet: return "sheet"
        }
    }

    /// The label on the switch.
    var label: String {
        switch self {
        case .keys: return "Keys"
        case .sheet: return "Sheet"
        }
    }

    init?(name: String) {
        guard let found = Self.choices.first(where: { $0.name == name }) else { return nil }
        self = found
    }
}

extension LoopBars {
    /// "5:8" as in `-loop 5:8`; nil when it is not two whole numbers with 1 <= from <= to.
    init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let from = Int(parts[0]), let to = Int(parts[1]), from >= 1, to >= from else {
            return nil
        }
        self.init(from: from, to: to)
    }

    /// The text form of `init(text:)`.
    var text: String { "\(from):\(to)" }
}

// MARK: - Remembered choices

/// What the player chose for one song, as remembered between launches.
struct SongChoices: Sendable, Equatable {
    var hands: HandSelection = .both
    var speed: Double = 1
    var loop: LoopBars?
}

/// The choices the app remembers, kept in `UserDefaults`.
///
/// The way to play, note letters, finger numbers, the Keys / Sheet choice, Rewind on mistakes, the
/// way it rewinds, Sustain and Microphone are one setting each for the whole app.
/// Hands, speed and loop are kept per song, under keys made from the song's file name
/// (without `.json`): `song.<file name>.hands`, `.speed` and `.loop`. Each choice is saved
/// on its own, so changing one never writes the others. A `song.<file name>.mode` saved by an
/// earlier version is no longer read.
struct PracticePreferences {
    static let noteLettersKey = "showNoteLetters"
    /// The old on/off finger setting; read once so a saved "off" is kept.
    static let fingerNumbersKey = "showFingerNumbers"
    static let fingerDisplayKey = "fingerDisplay"
    static let notesDisplayKey = "notesDisplay"
    static let rewindOnMistakesKey = "rewindOnMistakes"
    static let rewindMethodKey = "rewindMethod"
    static let sustainAutoNotesKey = "sustainAutoNotes"
    /// Not `mic`: `-mic` is a launch option (see `playModeKey`).
    static let microphoneKey = "microphone"
    /// Not `mode`: `-mode` is a launch option, and launch options also show up in `UserDefaults`'
    /// argument domain under their own name.
    static let playModeKey = "playMode"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Whole app

    /// The way to play, for every song. Wait for me until changed; a saved name that is not a mode is ignored.
    func playMode() -> PlayMode {
        defaults.string(forKey: Self.playModeKey).flatMap { PlayMode(name: $0) } ?? .wait
    }

    func setPlayMode(_ mode: PlayMode) {
        defaults.set(mode.name, forKey: Self.playModeKey)
    }

    /// Letters on falling notes. On until switched off.
    func showsNoteLetters() -> Bool {
        defaults.object(forKey: Self.noteLettersKey) as? Bool ?? true
    }

    func setShowsNoteLetters(_ value: Bool) {
        defaults.set(value, forKey: Self.noteLettersKey)
    }

    /// When finger numbers show on notes and keys. At hand shifts until changed; a choice saved by
    /// the old on/off switch counts when it was "off".
    func fingerDisplay() -> FingerDisplay {
        if let saved = defaults.string(forKey: Self.fingerDisplayKey).flatMap({ FingerDisplay(rawValue: $0) }) {
            return saved
        }
        if defaults.object(forKey: Self.fingerNumbersKey) as? Bool == false { return .off }
        return .shifts
    }

    func setFingerDisplay(_ value: FingerDisplay) {
        defaults.set(value.rawValue, forKey: Self.fingerDisplayKey)
    }

    /// The falling notes or the sheet music above the keyboard. The falling notes until switched.
    func notesDisplay() -> NotesDisplay {
        defaults.string(forKey: Self.notesDisplayKey).flatMap { NotesDisplay(name: $0) } ?? .keys
    }

    func setNotesDisplay(_ display: NotesDisplay) {
        defaults.set(display.name, forKey: Self.notesDisplayKey)
    }

    /// Rewinding after three wrong keys in three seconds. Off until switched on.
    func rewindsOnMistakes() -> Bool {
        defaults.object(forKey: Self.rewindOnMistakesKey) as? Bool ?? false
    }

    func setRewindsOnMistakes(_ value: Bool) {
        defaults.set(value, forKey: Self.rewindOnMistakesKey)
    }

    /// Where a rewind lands. Two notes back until changed; a saved name that is not a method is ignored.
    func rewindMethod() -> RewindMethod {
        defaults.string(forKey: Self.rewindMethodKey).flatMap { RewindMethod(rawValue: $0) } ?? .twoNotesBack
    }

    func setRewindMethod(_ value: RewindMethod) {
        defaults.set(value.rawValue, forKey: Self.rewindMethodKey)
    }

    /// Holding the keys the app plays until the next bar line. On until switched off.
    func sustainsAutoNotes() -> Bool {
        defaults.object(forKey: Self.sustainAutoNotesKey) as? Bool ?? true
    }

    func setSustainsAutoNotes(_ value: Bool) {
        defaults.set(value, forKey: Self.sustainAutoNotesKey)
    }

    /// Listening through the microphone while no piano is connected. On until switched off.
    func usesMicrophone() -> Bool {
        defaults.object(forKey: Self.microphoneKey) as? Bool ?? true
    }

    func setUsesMicrophone(_ value: Bool) {
        defaults.set(value, forKey: Self.microphoneKey)
    }

    // MARK: Per song

    static func key(_ field: String, song id: String) -> String {
        "song.\(id).\(field)"
    }

    /// What was remembered for this song; anything missing or unreadable is the default.
    func choices(forSong id: String) -> SongChoices {
        var choices = SongChoices()
        if let text = defaults.string(forKey: Self.key("hands", song: id)), let hands = HandSelection(name: text) {
            choices.hands = hands
        }
        if let speed = defaults.object(forKey: Self.key("speed", song: id)) as? Double, speed.isFinite {
            choices.speed = speed
        }
        if let text = defaults.string(forKey: Self.key("loop", song: id)) {
            choices.loop = LoopBars(text: text)
        }
        return choices
    }

    func setHands(_ hands: HandSelection, forSong id: String) {
        defaults.set(hands.name, forKey: Self.key("hands", song: id))
    }

    func setSpeed(_ speed: Double, forSong id: String) {
        defaults.set(speed, forKey: Self.key("speed", song: id))
    }

    /// `nil` forgets the loop.
    func setLoop(_ loop: LoopBars?, forSong id: String) {
        if let loop {
            defaults.set(loop.text, forKey: Self.key("loop", song: id))
        } else {
            defaults.removeObject(forKey: Self.key("loop", song: id))
        }
    }
}
