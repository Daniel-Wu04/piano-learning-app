import Foundation
import Observation
import OSLog
import PianoCore

/// What the microphone does for the practice screen: the Microphone row's caption and `mic=` in the
/// test state. The raw value is the test state's word.
enum MicrophoneStatus: String, Sendable, Equatable {
    /// No microphone in this launch (`-uitest` without `-mic on` or `-mic test`).
    case noMicrophone = "none"
    /// The Microphone switch is off.
    case off
    /// A piano is connected: its keys come by cable.
    case piano
    case asking
    case listening
    case denied
    case unavailable
}

/// All UI state of the practice screen. Every practice rule lives in `PracticeSession`;
/// this class only feeds it time, key presses and settings, and keeps what the screen needs to
/// draw: which keys are held, which flashed red, which the app is sounding, and whether the song
/// is playing or paused.
@MainActor
@Observable
final class PracticeModel {
    /// How long a wrong key stays red.
    static let wrongFlashDuration = 0.3
    /// One frame never moves the song by more than this many real seconds.
    static let maxFrameStep = 0.1
    /// The speed control moves in steps of this many percent.
    static let speedStepPercent = 5
    /// Real seconds the notes fall before a landing (after a rewind, and where a loop starts).
    static let runUpSeconds = 1.0
    /// Notes starting this close to the song time can belong to the step that is waiting
    /// (`PracticeSession` groups notes starting within 0.03 s into one step).
    private static let stepWindow = 0.031
    /// Looks back this far, from where the song stood before the events came, for the note behind an
    /// `.autoOn` event (in the timed modes one frame moves the song at most `maxFrameStep * 1.5` seconds).
    private static let autoNoteLookback = 0.5
    /// The song time when the last batch of events had been applied. In My pace one frame can slide
    /// the song over several seconds, so the notes it started lie between this and the new song time.
    @ObservationIgnored private var songTimeAfterLastEvents = -Double.infinity
    /// The bar the song was in when the last batch of events had been applied (Sustain): the index of
    /// the last bar start at or before the song time, -1 before the first.
    @ObservationIgnored private var barAfterLastEvents = -1
    /// Two song times closer than this are the same moment.
    private static let sameMoment = 1e-6
    /// A drag stops this many song seconds short of the end of the song.
    private static let scrubEndMargin = 0.05

    /// A key the player is holding. `hand` is set once the press hit a note.
    struct KeyPress: Equatable {
        var hand: Hand?
    }

    /// A key the player has to press now, with what the note says about it.
    struct PendingKey: Equatable, Identifiable {
        let midi: Int
        let hand: Hand
        let finger: Int?
        /// Whether the finger number shows on the key, under the finger setting (`fingerDisplay`).
        let showsFinger: Bool
        var id: Int { midi }
    }

    /// A note that just sounded at the landing line, for the hit effect: the player hit it
    /// (`byPlayer`) or the app played it.
    struct HitMark: Equatable {
        let midi: Int
        let hand: Hand
        /// Real time (`clock` scale) at which it sounded.
        let time: Double
        let byPlayer: Bool
    }

    /// A hit mark is kept this many real seconds: the longest a hit effect may last.
    static let hitMarkLifetime = 0.8

    /// What kind of slip an entry of the slip log is. The order is the order a tie goes in.
    enum SlipKind: String, CaseIterable {
        /// A key that is in no note near (`Event.wrong`).
        case wrong
        /// Play in time: a note whose time passed without a press.
        case missed
        /// The right key, before its note's hit window.
        case early
        /// The right key, after its note's hit window.
        case late

        /// How the end card names it: "mostly wrong keys".
        var word: String { self == .wrong ? "wrong keys" : rawValue }
    }

    /// One slip of this run of the song.
    struct Slip: Equatable {
        var kind: SlipKind
        /// Song seconds: the note's start (missed, early, late), or where the song was (wrong).
        let songTime: Double
        /// The note, for the three note kinds.
        let noteIndex: Int?
        /// Real time (`clock` scale) at which it was noted. A late press on a missed note turns that
        /// entry into a late one, noted at the press.
        var time: Double
    }

    /// The slip log keeps this many entries; the oldest go first.
    static let slipLimit = 600

    /// A bar of the end card: its number, how many slips it holds, and their commonest kind.
    struct WorstBar: Equatable {
        let bar: Int
        let count: Int
        let kind: SlipKind
    }

    /// The label over a key at the landing line: "late 0.18s", "early 0.18s" or "missed".
    struct TimingLabel: Equatable {
        let midi: Int
        let text: String
        /// `.early` or `.late` (the look's `offTime` colour) or `.missed` (its `wrongKey` colour).
        let kind: SlipKind
        /// Real time (`clock` scale) at which it was made.
        let time: Double
    }

    /// A timing label is kept this many real seconds.
    nonisolated static let timingLabelLifetime = 1.2

    /// "Too fast" or "Too slow", shown for a moment after a rewind caused by timing.
    struct RewindMessage: Equatable {
        /// More early keys than late ones: the player rushes.
        let tooFast: Bool
        /// Real time (`clock` scale) at which it goes.
        let ends: Double

        var text: String { tooFast ? "Too fast" : "Too slow" }
    }

    /// How long the rewind message shows, in real seconds.
    static let rewindMessageDuration = 1.5
    /// The rewind message reads the slips noted this many real seconds before the rewind.
    static let rewindMessageLookBack = 3.0

    let song: Song
    /// The song's file name without `.json`, the key its choices are remembered under.
    let songID: String?
    let layout: KeyLayout

    private(set) var session: PracticeSession
    /// A copy of `session.settings`, changed only when a setting changes. The controls read this,
    /// not `session`: `session` changes every frame while the song runs, and a segmented picker
    /// redrawn every frame drops every tap.
    private(set) var settings: Settings
    private(set) var isPlaying: Bool
    /// Real seconds (display link timestamp); drives the pulsing outline and the red flash.
    private(set) var clock: Double = 0
    /// Keys under a finger right now.
    private(set) var presses: [Int: KeyPress] = [:]
    /// Wrong keys, with the `clock` value at which their red flash ends.
    private(set) var wrongFlashEnds: [Int: Double] = [:]
    /// Keys sounding because of the app (Listen mode, and the hand the player is not playing),
    /// with the hand of the note. Set by `.autoOn`, cleared by `.autoOff`.
    private(set) var autoLit: [Int: Hand] = [:]
    /// Set when the song ends (the session's `.finished` event), with the way it was played then.
    private(set) var finishedSummary: Summary?
    private(set) var finishedMode: PlayMode?
    /// The section being looped, as bar numbers; nil when no loop is on.
    private(set) var loopBars: LoopBars?
    /// Letters on falling notes.
    private(set) var showNoteLetters: Bool
    /// When finger numbers show on falling notes and on keys: never, where the hand moves, or always.
    private(set) var fingerDisplay: FingerDisplay
    /// The notes sounded in the last `hitMarkLifetime` seconds, oldest first, for the hit effect.
    private(set) var hitMarks: [HitMark] = []
    /// Hit marks made so far, for the UI tests.
    private(set) var hitMarksStarted = 0
    /// What the area above the keyboard shows. Always `.keys` for a song without sheet files.
    private(set) var display: NotesDisplay
    /// True from the first time the sheet music was chosen: the sheet view is made then and kept.
    private(set) var sheetRequested: Bool
    /// The notes the sheet music draws in colour, from the engine's hits and misses.
    private(set) var sheetNoteStates = SheetNoteStates()
    /// Counts the times song time jumped (seek, restart, loop), so the sheet music finds its place again.
    private(set) var timelineJumps = 0
    /// The sheet music files of this song; nil when it has none.
    let sheetFiles: SheetFiles?
    /// What the sheet music page answered to loading the score; nil until it answered.
    private(set) var sheetLoad: SheetLoadResult?
    /// Key-down events received from the key inputs (on-screen keyboard, piano and microphone), for the UI tests.
    private(set) var keyDownCount = 0
    /// Red flashes started (one per wrong key), for the UI tests: a flash is shorter than one tap of
    /// the UI tests takes, so they cannot always see it while it lasts.
    private(set) var wrongFlashesStarted = 0
    /// Right keys pressed at the wrong moment (`Event.offTime`), with the `clock` value at which their
    /// amber flash ends.
    private(set) var offTimeFlashEnds: [Int: Double] = [:]
    /// The slip log of this run of the song, oldest first, at most `slipLimit` entries: wrong keys,
    /// missed notes, and right keys pressed early or late. Seeks, rewinds and loop wraps keep it;
    /// `restart()` empties it. Written when events come, never per frame.
    private(set) var slips: [Slip] = []
    /// The newest timing label of each key, each kept `timingLabelLifetime` real seconds.
    private(set) var timingLabels: [Int: TimingLabel] = [:]
    /// The newest timing label made since the start or the last restart, kept after it has gone from
    /// the screen, for the UI tests.
    private(set) var newestTimingLabel: TimingLabel?
    /// "Too fast" or "Too slow" while it shows after a rewind; nil otherwise.
    private(set) var rewindMessage: RewindMessage?
    /// True while a finger drags through the song (falling notes or sheet music). The song does not
    /// advance meanwhile, and `isPlaying` keeps its value, so the song carries on when the finger lifts.
    private(set) var isScrubbing = false
    /// Rewind on mistakes: three wrong keys in three seconds send the song back (Wait for me, Play in
    /// time and My pace). Whole app; a launch option wins for that launch.
    private(set) var rewindOnMistakes: Bool
    /// Where a rewind lands. Whole app; a launch option wins for that launch.
    private(set) var rewindMethod: RewindMethod
    /// Sustain: a key the app plays is held past the end of its drawn note, until the next bar line.
    /// Whole app; a launch option wins for that launch.
    private(set) var sustainAutoNotes: Bool
    /// Keys whose note the engine has ended but whose note-off has not been sent yet (Sustain).
    /// Changes while the song runs, so no view that holds controls may read it.
    private var heldKeys: Set<Int> = []
    /// Real time (`clock` scale) at which the countdown after a rewind ends; nil when none runs.
    /// While it is set the song does not advance and the player's keys are not judged.
    private(set) var countdownEnds: Double?
    /// Rewinds so far, for the UI tests.
    private(set) var rewindCount = 0
    /// Where the last rewind landed, in song seconds (the song itself stands one run-up earlier); nil
    /// before any rewind. For the UI tests.
    private(set) var lastLanding: Double?
    /// True from opening the song until the player starts it (the Start button, play or restart).
    /// The song stands still meanwhile and keys are not judged.
    private(set) var awaitingStart: Bool
    /// The Microphone switch: the microphone listens while no piano is connected. Whole app; a
    /// launch option wins for that launch.
    private(set) var microphoneOn: Bool
    /// The microphone is wanted now: between `start()` and `stop()`, in the foreground, the switch
    /// on, no piano connected, and there is a microphone (the app's, or `-mic test`'s).
    /// Written only when it changes.
    private(set) var microphoneWanted = false
    /// The last set given to the microphone's `setExpected` (under `-mic test`, the set it would have
    /// been given). Written only when it changes.
    private(set) var microphoneExpected: Set<Int> = []
    /// Key-downs that came from the microphone (under `-mic test`, on-screen keys while it is wanted),
    /// for the UI tests.
    private(set) var micKeyCount = 0

    @ObservationIgnored let onScreenInput = OnScreenKeyInput()
    @ObservationIgnored private let output: any NoteOutput
    @ObservationIgnored private let pianoInput: (any KeyInput)?
    @ObservationIgnored private let microphone: (any MicrophoneInput)?
    @ObservationIgnored private let pianoIsConnected: @MainActor () -> Bool
    /// `-mic test`: no audio; while the microphone is wanted, on-screen keys count as heard by it.
    @ObservationIgnored private let testMicrophone: Bool
    /// Between `start()` and `stop()`.
    @ObservationIgnored private var isRunning = false
    /// The app is in the foreground (`setInForeground`).
    @ObservationIgnored private var isInForeground = true
    @ObservationIgnored private let preferences: PracticePreferences
    @ObservationIgnored private let autohit: Bool
    @ObservationIgnored private let autohitSkip: Int?
    /// The start of every note, for snapping where a drag through the song lands.
    @ObservationIgnored private let noteStarts: [Double]
    /// Indices of the notes where a hand takes a new position (`HandShift`), found once.
    @ObservationIgnored let shiftNotes: Set<Int>
    /// `-autohit-skip`: indices of the player notes autohit leaves out in Play in time.
    @ObservationIgnored private var autohitSkipped: Set<Int> = []
    /// The wrong keys of the last few seconds, for Rewind on mistakes.
    @ObservationIgnored private var mistakes = MistakeRewind()
    @ObservationIgnored private let frameClock = FrameClock()
    @ObservationIgnored private var lastTimestamp: Double?
    private static let log = Logger(subsystem: "app.pianolearning.ipad", category: "practice")

    /// The key inputs wired to this model: the on-screen keyboard and, when given, the piano.
    /// Both go through the same `keyDown` / `keyUp`. The microphone is wired on its own.
    private var inputs: [any KeyInput] {
        if let pianoInput { return [onScreenInput, pianoInput] }
        return [onScreenInput]
    }

    /// The starting choices are the remembered ones for `songID`, with the launch options on top.
    /// Nothing is saved here: a launch option lasts for that launch only.
    /// `sheet` is where the song's sheet music files are, when it has some.
    /// `microphone` listens while no piano is connected; `pianoIsConnected` tells whether one is.
    init(
        song: Song,
        songID: String? = nil,
        sheet: SheetFiles? = nil,
        options: LaunchOptions = LaunchOptions(),
        output: any NoteOutput = NullNoteOutput(),
        pianoInput: (any KeyInput)? = nil,
        preferences: PracticePreferences = PracticePreferences(),
        microphone: (any MicrophoneInput)? = nil,
        pianoIsConnected: @escaping @MainActor () -> Bool = { false }
    ) {
        self.song = song
        self.songID = songID
        self.layout = KeyLayout.fitting(song)
        self.output = output
        self.pianoInput = pianoInput
        self.preferences = preferences
        self.microphone = microphone
        self.pianoIsConnected = pianoIsConnected
        self.testMicrophone = options.micTest
        self.microphoneOn = options.mic ?? preferences.usesMicrophone()
        self.autohit = options.autohit
        self.autohitSkip = options.autohitSkip
        self.noteStarts = song.notes.map(\.start)
        self.shiftNotes = HandShift.noteIndices(in: song.notes)
        // A song opens standing still with the Start button. `-autostart` and `-autohit` start it at
        // once; `-paused` opens it paused without the button (scripts and tests).
        let awaitingStart = !options.autostart && !options.autohit && !options.paused
        self.awaitingStart = awaitingStart
        self.isPlaying = !options.paused && !awaitingStart
        self.showNoteLetters = options.letters ?? preferences.showsNoteLetters()
        self.fingerDisplay = options.fingers ?? preferences.fingerDisplay()
        self.rewindOnMistakes = options.rewind ?? preferences.rewindsOnMistakes()
        self.rewindMethod = options.rewindMethod ?? preferences.rewindMethod()
        self.sustainAutoNotes = options.sustain ?? preferences.sustainsAutoNotes()
        self.sheetFiles = sheet
        let chosenDisplay = options.view ?? preferences.notesDisplay()
        self.display = sheet == nil ? .keys : chosenDisplay
        self.sheetRequested = sheet != nil && chosenDisplay == .sheet

        let remembered = songID.map { preferences.choices(forSong: $0) } ?? SongChoices()
        let bars = Self.validLoop(options.loop ?? remembered.loop, in: song)
        let settings = Settings(
            mode: options.mode ?? preferences.playMode(),
            hands: options.hands ?? remembered.hands,
            speed: options.speed ?? remembered.speed,
            loop: bars.map { song.bars[$0.from - 1]...song.bars[$0.to] }
        )
        self.loopBars = bars
        self.settings = settings
        self.session = PracticeSession(song: song, settings: settings)
        rebuildAutohit()
        // A loop starts the song with a run-up to its first bar; `-seek` then wins, with no run-up.
        if let loop = settings.loop {
            applyReset(session.seek(to: loop.lowerBound, runUp: runUpSongSeconds))
        }
        if let seek = options.seek {
            applyReset(session.seek(to: seek))
        }
    }

    /// The loop when it names bars this song has (and its bar lines run forward), else nil.
    private static func validLoop(_ loop: LoopBars?, in song: Song) -> LoopBars? {
        guard let loop, loop.from >= 1, loop.to >= loop.from, loop.to < song.bars.count,
              song.bars[loop.from - 1] <= song.bars[loop.to] else { return nil }
        return loop
    }

    // MARK: Running

    /// Starts the frame clock and the key inputs. Called when the screen appears. The microphone gets
    /// a handler of its own, so its keys are known to be heard ones.
    func start() {
        lastTimestamp = nil
        onScreenInput.start { [weak self] event in self?.handleOnScreen(event) }
        pianoInput?.start { [weak self] event in self?.handle(event, heard: false) }
        microphone?.start { [weak self] event in self?.handle(event, heard: true) }
        frameClock.start { [weak self] timestamp in self?.frame(timestamp: timestamp) }
        isRunning = true
        refreshMicrophone()
    }

    /// Stops everything the model started, silences the output and clears the keys the app lit.
    /// Called when the screen goes.
    func stop() {
        frameClock.stop()
        isRunning = false
        refreshMicrophone()
        for input in inputs { input.stop() }
        microphone?.stop()
        silenceOutput()
        autoLit = [:]
    }

    /// One screen refresh. `timestamp` is real time in seconds.
    func frame(timestamp: Double) {
        // After everything this frame changed, also on the early return below.
        defer { refreshMicrophone() }
        let elapsed = lastTimestamp.map { min(max(timestamp - $0, 0), Self.maxFrameStep) } ?? 0
        lastTimestamp = timestamp
        clock = timestamp
        wrongFlashEnds = wrongFlashEnds.filter { $0.value > timestamp }
        if let oldest = hitMarks.first, timestamp - oldest.time > Self.hitMarkLifetime {
            hitMarks.removeAll { timestamp - $0.time > Self.hitMarkLifetime }
        }
        // Only written when something has run out, so a frame without that changes nothing here.
        if offTimeFlashEnds.values.contains(where: { $0 <= timestamp }) {
            offTimeFlashEnds = offTimeFlashEnds.filter { $0.value > timestamp }
        }
        if timingLabels.values.contains(where: { timestamp - $0.time > Self.timingLabelLifetime }) {
            timingLabels = timingLabels.filter { timestamp - $0.value.time <= Self.timingLabelLifetime }
        }
        if let rewindMessage, rewindMessage.ends <= timestamp { self.rewindMessage = nil }
        // The countdown runs on real time, whether the song is paused or not.
        if let ends = countdownEnds, ends <= timestamp { countdownEnds = nil }
        guard isPlaying, !isScrubbing, countdownEnds == nil else { return }
        if autohit && session.settings.mode == .inTime {
            advanceAutohitting(elapsed: elapsed)
        } else {
            apply(session.advance(by: elapsed), from: .time)
            if autohit { pressPendingKeys() }
        }
    }

    /// The player starts the song that was just opened.
    func beginSong() {
        guard awaitingStart else { return }
        awaitingStart = false
        isPlaying = true
    }

    func togglePlaying() {
        guard !session.isFinished else { return }
        if awaitingStart {
            beginSong()
            return
        }
        isPlaying.toggle()
        if !isPlaying {
            silenceOutput()
            autoLit = [:]
            mistakes.reset()
        }
    }

    /// The app left the foreground: a song that is playing is paused, so it does not run on unheard,
    /// and nothing the app was sounding stays on. Does nothing for a song that is not playing, was
    /// not started or is finished.
    func pauseForBackground() {
        guard isPlaying, !awaitingStart, !session.isFinished else { return }
        isPlaying = false
        silenceOutput()
        autoLit = [:]
        // Also forgets the wrong keys so far.
        cancelCountdown()
    }

    /// The app came to the foreground (`true`, scene phase `.active`) or went to the background
    /// (`false`). The microphone listens only in the foreground.
    func setInForeground(_ value: Bool) {
        isInForeground = value
        refreshMicrophone()
    }

    func restart() {
        awaitingStart = false
        cancelCountdown()
        applyReset(session.restart())
        sheetNoteStates = SheetNoteStates()
        timelineJumps += 1
        presses = [:]
        wrongFlashEnds = [:]
        offTimeFlashEnds = [:]
        slips = []
        timingLabels = [:]
        newestTimingLabel = nil
        autoLit = [:]
        finishedSummary = nil
        finishedMode = nil
        isPlaying = true
    }

    /// Jumps to `time` (song seconds). A finished song becomes playable again. A countdown after a
    /// rewind is cancelled: the player chose another place.
    func seek(to time: Double) {
        cancelCountdown()
        jump(to: time)
    }

    /// The jump itself, with the countdown left alone (the rewind's own jump must not cancel the
    /// countdown it is about to start). A paused song sounds nothing after the jump, and no key
    /// stays lit. `runUp` (song seconds) puts the song that far before `time`; the notes fall in
    /// from there and nothing before `time` is played or asked.
    private func jump(to time: Double, runUp: Double = 0) {
        autoLit = [:]
        finishedSummary = nil
        finishedMode = nil
        applyReset(session.seek(to: time, runUp: runUp))
        if !isPlaying {
            silenceOutput()
            autoLit = [:]
        }
        timelineJumps += 1
        resyncSheetNoteStates()
    }

    /// A finger went down on the notes and started to drag: silences what the app was sounding and
    /// holds the song still. Whether the song was playing is not touched.
    func beginScrub() {
        cancelCountdown()
        isScrubbing = true
        silenceOutput()
        autoLit = [:]
    }

    /// The finger is now at `time` (song seconds): the song jumps there, kept between the count-in
    /// and just short of the end of the song (a drag cannot finish the song while the finger is down).
    func scrub(to time: Double) {
        guard time.isFinite else { return }
        let lowest = -settings.leadIn
        let highest = max(song.endTime - Self.scrubEndMargin, lowest)
        seek(to: min(max(time, lowest), highest))
    }

    /// The finger lifted: the song lands on the bar start or note start nearby, else where it is,
    /// and moves again if it was playing.
    func endScrub() {
        seek(to: ScrubSnap.landing(for: session.songTime, bars: song.bars, noteStarts: noteStarts))
        isScrubbing = false
    }

    /// Jumps to a place on the whole song: 0 is the start, 1 is the end.
    func seek(toFraction fraction: Double) {
        guard fraction.isFinite else { return }
        seek(to: min(max(fraction, 0), 1) * song.endTime)
    }

    // MARK: Choices

    /// Whether the song has sheet music to switch to.
    var hasSheet: Bool { sheetFiles != nil }

    var mode: PlayMode { settings.mode }
    var hands: HandSelection { settings.hands }
    var speed: Double { settings.speed }
    /// Speed as a whole percent, for the speed control.
    var speedPercent: Int { Int((speed * 100).rounded()) }

    /// A loop needs at least two bar lines (one whole bar).
    var canLoop: Bool { song.bars.count >= 2 }
    /// The last bar number a loop can name.
    var lastBar: Int { max(song.bars.count - 1, 0) }

    /// The number (from 1) of the bar the song time is in: the last bar line at or before the song
    /// time, counted from 1, kept between bar 1 and the last bar. Reads the song time, so only a
    /// button's action or a model method may read it, never a view's `body`.
    var currentBar: Int {
        let time = session.songTime
        let index = song.bars.lastIndex { $0 <= time } ?? -1
        return min(max(index + 1, 1), max(lastBar, 1))
    }

    /// How far before a landing the song starts, in song seconds: `runUpSeconds` of real time at the
    /// current speed. None in My pace, where nothing moves by itself.
    private var runUpSongSeconds: Double {
        settings.mode == .pace ? 0 : Self.runUpSeconds * settings.speed
    }

    /// The hands whose notes are drawn dim: the one the player is not practising.
    var dimmedHands: Set<Hand> {
        guard session.settings.mode != .listen else { return [] }
        switch session.settings.hands {
        case .both: return []
        case .left: return [.right]
        case .right: return [.left]
        }
    }

    /// Sets the way to play and remembers it for the whole app (every song opens in it).
    func setMode(_ mode: PlayMode) {
        guard mode != session.settings.mode else { return }
        // A countdown must not survive a change of the way to play.
        cancelCountdown()
        change { $0.mode = mode }
        preferences.setPlayMode(mode)
    }

    func setHands(_ hands: HandSelection) {
        guard hands != session.settings.hands else { return }
        change { $0.hands = hands }
        if let songID { preferences.setHands(hands, forSong: songID) }
    }

    /// Sets the speed (1 = full speed); the engine keeps it between 0.25 and 1.5.
    func setSpeed(_ speed: Double) {
        change { $0.speed = speed }
        if let songID { preferences.setSpeed(session.settings.speed, forSong: songID) }
    }

    /// Moves the speed by `steps` times `speedStepPercent` percent, staying on whole steps.
    func stepSpeed(by steps: Int) {
        let range = Settings.speedRange
        let lowest = Int((range.lowerBound * 100).rounded())
        let highest = Int((range.upperBound * 100).rounded())
        let target = speedPercent + steps * Self.speedStepPercent
        setSpeed(Double(min(max(target, lowest), highest)) / 100)
    }

    /// Loops bars `from` to `to` (both included) and jumps to the start of bar `from`, one run-up
    /// before it so the notes fall in.
    func setLoop(from: Int, to: Int) {
        guard canLoop else { return }
        let low = min(max(from, 1), lastBar)
        let high = min(max(to, low), lastBar)
        guard song.bars[low - 1] <= song.bars[high] else { return }
        let range = song.bars[low - 1]...song.bars[high]
        loopBars = LoopBars(from: low, to: high)
        change { $0.loop = range }
        if let songID { preferences.setLoop(loopBars, forSong: songID) }
        cancelCountdown()
        jump(to: range.lowerBound, runUp: runUpSongSeconds)
    }

    func clearLoop() {
        loopBars = nil
        change { $0.loop = nil }
        if let songID { preferences.setLoop(nil, forSong: songID) }
    }

    func setShowNoteLetters(_ value: Bool) {
        showNoteLetters = value
        preferences.setShowsNoteLetters(value)
    }

    /// Sets when finger numbers show and remembers the choice for the whole app.
    func setFingerDisplay(_ value: FingerDisplay) {
        fingerDisplay = value
        preferences.setFingerDisplay(value)
    }

    /// Finger numbers show somewhere (at hand shifts or always). The sheet music reads this.
    var showFingerNumbers: Bool { fingerDisplay != .off }

    /// The on/off form of `setFingerDisplay`: on is "always".
    func setShowFingerNumbers(_ value: Bool) {
        setFingerDisplay(value ? .always : .off)
    }

    /// Whether the finger number of note `index` shows, under the finger setting. False for a note
    /// without a finger.
    func showsFinger(forNote index: Int) -> Bool {
        guard song.notes.indices.contains(index), song.notes[index].finger != nil else { return false }
        switch fingerDisplay {
        case .off: return false
        case .shifts: return shiftNotes.contains(index)
        case .always: return true
        }
    }

    /// Switches Rewind on mistakes on or off and remembers the choice for the whole app.
    /// Switching it off cancels a countdown that is running.
    func setRewindOnMistakes(_ value: Bool) {
        rewindOnMistakes = value
        preferences.setRewindsOnMistakes(value)
        if !value { cancelCountdown() }
    }

    /// Chooses where a rewind lands and remembers the choice for the whole app.
    func setRewindMethod(_ method: RewindMethod) {
        rewindMethod = method
        preferences.setRewindMethod(method)
    }

    /// Switches Sustain on or off and remembers the choice for the whole app. Switching it off lets go
    /// of the keys held so far.
    func setSustainAutoNotes(_ value: Bool) {
        sustainAutoNotes = value
        preferences.setSustainsAutoNotes(value)
        if !value { releaseHeldKeys() }
    }

    /// Switches the microphone on or off and remembers the choice for the whole app.
    func setMicrophoneOn(_ value: Bool) {
        microphoneOn = value
        preferences.setUsesMicrophone(value)
        refreshMicrophone()
    }

    /// Shows the falling notes or the sheet music, and remembers the choice for the whole app.
    /// A song without sheet files stays on the keys.
    func setDisplay(_ newDisplay: NotesDisplay) {
        guard hasSheet, newDisplay != display else { return }
        display = newDisplay
        if newDisplay == .sheet { sheetRequested = true }
        preferences.setNotesDisplay(newDisplay)
    }

    /// Hands new settings to the session. A new mode or hands switches everything the app was sounding off.
    /// A song that stands still sounds nothing after the change, and no key stays lit.
    private func change(_ edit: (inout Settings) -> Void) {
        let old = session.settings
        var new = old
        edit(&new)
        guard new != old else { return }
        if new.mode != old.mode || new.hands != old.hands { autoLit = [:] }
        applyReset(session.apply(new))
        if !isPlaying {
            silenceOutput()
            autoLit = [:]
        }
        settings = session.settings
        rebuildAutohit()
    }

    // MARK: Key presses

    /// `heard`: the microphone heard the key. It is judged like any other, but a wrong one never
    /// counts towards a rewind (a microphone mishears now and then).
    func keyDown(_ midi: Int, heard: Bool = false) {
        presses[midi] = KeyPress()
        // During the countdown, before the song was started, while it is paused and while a finger
        // drags through it, the key lights up but is not judged: no hit, no wrong, no mistake.
        // (`keysAreJudged` is the same four conditions.)
        guard countdownEnds == nil, !awaitingStart, isPlaying, !isScrubbing else { return }
        apply(session.keyDown(midi), from: heard ? .heardKey : .keys)
    }

    func keyUp(_ midi: Int) {
        presses[midi] = nil
        apply(session.keyUp(midi), from: .keys)
    }

    /// A key event from an input; `heard`: it came from the microphone.
    private func handle(_ event: KeyEvent, heard: Bool) {
        switch event {
        case let .down(midi):
            keyDownCount += 1
            if heard { micKeyCount += 1 }
            keyDown(midi, heard: heard)
        case let .up(midi): keyUp(midi)
        }
        refreshExpectedKeys()
    }

    /// `-mic test`: while the microphone is wanted, the on-screen keys stand in for it.
    private func handleOnScreen(_ event: KeyEvent) {
        handle(event, heard: testMicrophone && microphoneWanted)
    }

    // MARK: Microphone

    /// How many steps ahead the microphone's listener is told about.
    static let expectedSteps = 2

    /// What the Microphone row says and the test state reads; the first that holds wins.
    var microphoneStatus: MicrophoneStatus {
        if microphone == nil && !testMicrophone { return .noMicrophone }
        if !microphoneOn { return .off }
        if pianoIsConnected() { return .piano }
        if testMicrophone { return microphoneWanted ? .listening : .asking }
        switch microphone?.state ?? .idle {
        // Idle while wanted: the question or the start is still to come.
        case .idle, .asking: return .asking
        case .listening: return .listening
        case .denied: return .denied
        case .unavailable: return .unavailable
        }
    }

    /// Keys are judged now: no countdown, the song was started, it plays, no finger drags through
    /// it. The same four conditions as the guard in `keyDown`.
    private var keysAreJudged: Bool {
        countdownEnds == nil && !awaitingStart && isPlaying && !isScrubbing
    }

    /// Works out whether the microphone is wanted and tells it only when that changed; then the
    /// keys it expects. Called by `start()`, `stop()`, every frame, the switch and the scene phase.
    private func refreshMicrophone() {
        let wanted = isRunning && isInForeground && microphoneOn && !pianoIsConnected()
            && (microphone != nil || testMicrophone)
        guard wanted != microphoneWanted else {
            refreshExpectedKeys()
            return
        }
        microphoneWanted = wanted
        if wanted {
            // Told once as listening becomes wanted, before it starts.
            refreshExpectedKeys(always: true)
            microphone?.setListening(true)
        } else {
            microphone?.setListening(false)
            refreshExpectedKeys()
        }
    }

    /// The keys of the next `expectedSteps` steps while the microphone is wanted and keys are judged,
    /// otherwise none. Sent only when the set changed (or `always`).
    private func refreshExpectedKeys(always: Bool = false) {
        let keys = microphoneWanted && keysAreJudged ? session.expectedKeys(steps: Self.expectedSteps) : []
        guard always || keys != microphoneExpected else { return }
        if keys != microphoneExpected { microphoneExpected = keys }
        microphone?.setExpected(keys)
    }

    // MARK: Sheet music

    /// The sheet music page answered: the score loaded (`result.ok`) or could not be shown.
    func sheetDidFinishLoading(_ result: SheetLoadResult) {
        sheetLoad = result
    }

    // MARK: Autohit

    /// `-autohit` in Wait for me: press every key the song is waiting for, as if a player did.
    private func pressPendingKeys() {
        var rounds = 0
        while session.isWaiting, rounds < 64 {
            rounds += 1
            for midi in session.pendingKeys.sorted() {
                keyDown(midi)
                keyUp(midi)
            }
        }
    }

    /// Whether the player (not the app) plays this note under the current settings.
    private func isPlayerNote(_ note: Note) -> Bool {
        switch session.settings.mode {
        case .listen: return false
        case .wait, .inTime, .pace:
            switch session.settings.hands {
            case .both: return true
            case .left: return note.hand == .left
            case .right: return note.hand == .right
            }
        }
    }

    /// Works out which player notes `-autohit-skip` leaves out: every n-th, counting from 1 in song order.
    private func rebuildAutohit() {
        autohitSkipped = []
        guard let skip = autohitSkip, skip >= 1 else { return }
        var ordinal = 0
        for (index, note) in song.notes.enumerated() where isPlayerNote(note) {
            ordinal += 1
            if ordinal % skip == 0 { autohitSkipped.insert(index) }
        }
    }

    /// `-autohit` in Play in time: moves song time forward in pieces so that each player note is
    /// pressed exactly at its start time, whatever the frame length.
    private func advanceAutohitting(elapsed: Double) {
        let speed = session.settings.speed
        var remaining = elapsed * speed
        var pieces = 0
        while !session.isFinished, pieces < 4096 {
            pieces += 1
            let time = session.songTime
            guard let target = nextAutohitStart(from: time, within: remaining), target - time <= remaining + Self.sameMoment else {
                apply(session.advance(by: remaining / speed), from: .time)
                return
            }
            let step = max(target - time, 0)
            apply(session.advance(by: step / speed), from: .time)
            remaining = max(remaining - step, 0)
            guard !session.isFinished else { return }
            pressAutohitNotes(at: session.songTime)
        }
    }

    /// Start of the earliest player note still to press that begins no later than `lookahead` song seconds ahead.
    private func nextAutohitStart(from time: Double, within lookahead: Double) -> Double? {
        var earliest: Double?
        for (index, note) in song.notes(overlapping: time...(time + lookahead + Self.sameMoment)) {
            guard isAutohitDue(index, note), note.start >= time - Self.sameMoment else { continue }
            if earliest == nil || note.start < earliest! { earliest = note.start }
        }
        return earliest
    }

    private func pressAutohitNotes(at time: Double) {
        let due = song.notes(overlapping: time...time).filter { entry in
            isAutohitDue(entry.index, entry.note) && abs(entry.note.start - time) <= Self.sameMoment
        }
        for entry in due {
            keyDown(entry.note.midi)
            keyUp(entry.note.midi)
        }
    }

    /// A player note that has not been pressed and that `-autohit-skip` does not leave out.
    private func isAutohitDue(_ index: Int, _ note: Note) -> Bool {
        isPlayerNote(note) && session.status(ofNote: index) == .upcoming && !autohitSkipped.contains(index)
    }

    // MARK: Events

    /// Where a batch of events came from. Sustain holds the keys the engine ends on its own, not the
    /// ones it ends because it silenced everything.
    private enum EventSource {
        /// `session.advance`: the song moved on in time.
        case time
        /// A key press.
        case keys
        /// A key press the microphone heard: as `keys`, but its wrong keys never count towards a rewind.
        case heardKey
        /// A seek, a restart or a settings change: the engine stopped everything it was sounding.
        case reset
    }

    /// Applies the events of a seek, a restart or a settings change. The held keys go first, so the
    /// note-offs the engine sends for its own keys are the only ones left to send.
    private func applyReset(_ events: @autoclosure () -> [Event]) {
        releaseHeldKeys()
        apply(events(), from: .reset)
    }

    private func apply(_ events: [Event], from source: EventSource) {
        var looped = false
        // The song time of the first of the three wrong keys, once the third has come.
        var rewindFrom: Double?
        for event in events {
            switch event {
            case let .autoOn(midi, velocity):
                let hand = hand(ofAutoNote: midi)
                autoLit[midi] = hand
                // The key is still down from its last note: the piano must let go of it before it can
                // start it again.
                if heldKeys.remove(midi) != nil { output.noteOff(midi: midi) }
                output.noteOn(midi: midi, velocity: velocity)
                addHitMark(midi: midi, hand: hand, byPlayer: false)
            case let .autoOff(midi):
                autoLit[midi] = nil
                if source != .reset && sustainIsActive {
                    heldKeys.insert(midi)
                } else {
                    output.noteOff(midi: midi)
                }
            case let .hit(noteIndex):
                let note = song.notes[noteIndex]
                if presses[note.midi] != nil { presses[note.midi]?.hand = note.hand }
                sheetNoteStates.missed.remove(noteIndex)
                sheetNoteStates.hit.insert(noteIndex)
                addHitMark(midi: note.midi, hand: note.hand, byPlayer: true)
            case let .wrong(midi):
                wrongFlashEnds[midi] = clock + Self.wrongFlashDuration
                wrongFlashesStarted += 1
                noteSlip(.wrong, songTime: session.songTime, noteIndex: nil)
                // A wrong key the microphone heard flashes and counts, but may be misheard: never a rewind.
                if rewindFrom == nil, rewindIsArmed, source != .heardKey {
                    rewindFrom = mistakes.recordWrong(at: clock, songTime: session.songTime)
                }
            case let .offTime(noteIndex, offset):
                // The right key at the wrong moment: amber, no shake, not a wrong key.
                let midi = song.notes[noteIndex].midi
                offTimeFlashEnds[midi] = clock + Self.wrongFlashDuration
                noteOffTime(noteIndex: noteIndex, offset: offset)
                // It counts towards a rewind exactly as a wrong key does (and, like a wrong key, not
                // when the microphone heard it).
                if rewindFrom == nil, rewindIsArmed, source != .heardKey {
                    rewindFrom = mistakes.recordWrong(at: clock, songTime: session.songTime)
                }
            case let .missed(noteIndex):
                if !sheetNoteStates.hit.contains(noteIndex) { sheetNoteStates.missed.insert(noteIndex) }
                noteMissed(noteIndex)
            case .looped:
                autoLit = [:]
                releaseHeldKeys()
                looped = true
                timelineJumps += 1
                Self.record("looped: loops=\(session.loopsCompleted)")
            case let .finished(summary):
                autoLit = [:]
                finishedSummary = summary
                finishedMode = session.settings.mode
                silenceOutput()
                report(summary)
            }
        }
        // A loop starts its section again: what was hit or missed there is judged anew.
        if looped { resyncSheetNoteStates() }
        // After the loop, not inside it: the jump applies events of its own.
        if let rewindFrom { rewind(firstWrong: rewindFrom) }
        songTimeAfterLastEvents = session.songTime
        settleBar(releasing: source == .time)
    }

    // MARK: Sustain

    /// Sustain holds keys: the switch is on and the song has a bar line to hold them until (it takes
    /// two bar starts to make one bar).
    private var sustainIsActive: Bool {
        sustainAutoNotes && song.bars.count >= 2
    }

    /// The bar the song time is in now. When it is not the bar of the last batch, the pedal changes:
    /// every held key is let go. Only a batch from `session.advance` can cross a bar line by playing;
    /// the others just note where the song is, so the next advance compares with the right bar.
    private func settleBar(releasing: Bool) {
        let time = session.songTime
        let bar = song.bars.lastIndex { $0 <= time } ?? -1
        if releasing && bar != barAfterLastEvents { releaseHeldKeys() }
        barAfterLastEvents = bar
    }

    /// Sends the note-off of every held key, lowest key first, and forgets them.
    private func releaseHeldKeys() {
        guard !heldKeys.isEmpty else { return }
        for midi in heldKeys.sorted() { output.noteOff(midi: midi) }
        heldKeys = []
    }

    /// Silences the piano. That sends the note-off of the held keys too (the output remembers which
    /// keys it switched on), so they are only forgotten here.
    private func silenceOutput() {
        output.allNotesOff()
        if !heldKeys.isEmpty { heldKeys = [] }
    }

    /// Records a note sounding now, for the hit effect. Not while a finger drags through the song
    /// (a drag passes many notes) and not in an `-autohit` run.
    private func addHitMark(midi: Int, hand: Hand, byPlayer: Bool) {
        guard !isScrubbing, !autohit else { return }
        hitMarks.append(HitMark(midi: midi, hand: hand, time: clock, byPlayer: byPlayer))
        hitMarksStarted += 1
    }

    // MARK: Rewind on mistakes

    /// Wrong keys count towards a rewind: the switch is on, the player plays (not Listen), no countdown
    /// runs, and this is not an `-autohit` run.
    private var rewindIsArmed: Bool {
        rewindOnMistakes && session.settings.mode != .listen && countdownEnds == nil && !autohit
    }

    /// Three wrong keys in three seconds, the first at song time `firstWrong`: the song goes back to
    /// where the chosen method says (not before the loop's start, never forward), one run-up earlier
    /// so the notes fall in to that landing. The song runs on at once: no countdown (Daniel,
    /// 2026-12-17: waiting breaks the flow when repeating one bar). The countdown code below is kept,
    /// unused, until he has tried this.
    private func rewind(firstWrong: Double) {
        silenceOutput()
        let target = MistakeRewind.landing(
            rewindMethod,
            firstWrong: firstWrong,
            songTime: session.songTime,
            bars: song.bars,
            songNotes: song.notes,
            playerNotes: song.notes.filter { isPlayerNote($0) },
            notBefore: settings.loop?.lowerBound
        )
        jump(to: target, runUp: runUpSongSeconds)
        lastLanding = target
        rewindCount += 1
        Self.record("rewound: to=\(String(format: "%.2f", target)) count=\(rewindCount)")
        rewindMessage = timingMessage()
    }

    /// "Too fast" or "Too slow" when the rewind came from timing: of the slips noted in the last
    /// `rewindMessageLookBack` real seconds, at least two are early or late and one way outnumbers
    /// the other. Nil otherwise.
    private func timingMessage() -> RewindMessage? {
        let recent = slips.filter { clock - $0.time <= Self.rewindMessageLookBack }
        let early = recent.filter { $0.kind == .early }.count
        let late = recent.filter { $0.kind == .late }.count
        guard early + late >= 2, early != late else { return nil }
        return RewindMessage(tooFast: early > late, ends: clock + Self.rewindMessageDuration)
    }

    // MARK: Slips

    /// Adds an entry to the slip log, dropping the oldest past `slipLimit`.
    private func noteSlip(_ kind: SlipKind, songTime: Double, noteIndex: Int?) {
        slips.append(Slip(kind: kind, songTime: songTime, noteIndex: noteIndex, time: clock))
        if slips.count > Self.slipLimit { slips.removeFirst(slips.count - Self.slipLimit) }
    }

    /// A right key `offset` song seconds from note `noteIndex`'s start: an early or late slip, and its
    /// label over the key with the distance in real seconds. A late press on a note whose newest entry
    /// is "missed" turns that entry into the late one: one slip, not two.
    private func noteOffTime(noteIndex: Int, offset: Double) {
        let note = song.notes[noteIndex]
        let kind: SlipKind = offset < 0 ? .early : .late
        if kind == .late, let newest = slips.lastIndex(where: { $0.noteIndex == noteIndex }), slips[newest].kind == .missed {
            slips[newest].kind = .late
            slips[newest].time = clock
        } else {
            noteSlip(kind, songTime: note.start, noteIndex: noteIndex)
        }
        let seconds = abs(offset) / session.settings.speed
        showTimingLabel(midi: note.midi, text: "\(kind.rawValue) \(String(format: "%.2f", seconds))s", kind: kind)
    }

    /// A note whose time passed without a press: a missed slip and, in Play in time, its label.
    private func noteMissed(_ noteIndex: Int) {
        let note = song.notes[noteIndex]
        noteSlip(.missed, songTime: note.start, noteIndex: noteIndex)
        if session.settings.mode == .inTime {
            showTimingLabel(midi: note.midi, text: "missed", kind: .missed)
        }
    }

    /// Puts a label over the key, in place of the one it had.
    private func showTimingLabel(midi: Int, text: String, kind: SlipKind) {
        let label = TimingLabel(midi: midi, text: text, kind: kind, time: clock)
        timingLabels[midi] = label
        newestTimingLabel = label
    }

    /// The bars with the most slips: up to three, most first, the earlier bar first on a tie, each
    /// with its commonest kind (a tie goes in `SlipKind` order). Bar N holds the song times from
    /// `song.bars[N - 1]` up to the next bar line; times before the first bar line are bar 1, and the
    /// last bar runs to the song's end.
    var worstBars: [WorstBar] {
        var kindsByBar: [Int: [SlipKind: Int]] = [:]
        for slip in slips {
            let bar = max((song.bars.lastIndex { $0 <= slip.songTime } ?? -1) + 1, 1)
            kindsByBar[bar, default: [:]][slip.kind, default: 0] += 1
        }
        let bars = kindsByBar.map { bar, kinds -> WorstBar in
            let most = kinds.values.max() ?? 0
            let kind = SlipKind.allCases.first { kinds[$0] == most } ?? .wrong
            return WorstBar(bar: bar, count: kinds.values.reduce(0, +), kind: kind)
        }
        let sorted = bars.sorted { $0.count != $1.count ? $0.count > $1.count : $0.bar < $1.bar }
        return Array(sorted.prefix(3))
    }

    /// The end card's "Loop it": loops bar `bar` alone (`setLoop`, which jumps one run-up before the
    /// bar and takes the card away) and plays it, with the slip log emptied as on a restart.
    func loopWorstBar(_ bar: Int) {
        setLoop(from: bar, to: bar)
        guard finishedSummary == nil else { return }
        slips = []
        awaitingStart = false
        isPlaying = true
    }

    /// Ends a countdown that is running and forgets the wrong keys so far.
    private func cancelCountdown() {
        countdownEnds = nil
        mistakes.reset()
    }

    /// Whole seconds left of the countdown (3, 2, 1), or nil when none runs.
    var countdownSecondsLeft: Int? {
        guard let countdownEnds else { return nil }
        let left = countdownEnds - clock
        guard left > 0 else { return nil }
        return min(max(Int(left.rounded(.up)), 1), Int(MistakeRewind.countdownSeconds))
    }

    /// Reads which notes are hit or missed from the engine, for after song time jumped.
    private func resyncSheetNoteStates() {
        var states = SheetNoteStates()
        for index in song.notes.indices {
            switch session.status(ofNote: index) {
            case .hit: states.hit.insert(index)
            case .missed: states.missed.insert(index)
            case .upcoming, .past: break
            }
        }
        if states != sheetNoteStates { sheetNoteStates = states }
    }

    /// The hand of the note the app is starting on `midi`: the latest note of that key that has begun.
    private func hand(ofAutoNote midi: Int) -> Hand {
        let time = session.songTime
        // After a jump back the earlier song time is ahead of now: then only the usual window counts.
        let from = min(time, max(songTimeAfterLastEvents, time - 60)) - Self.autoNoteLookback
        var best: Note?
        for (_, note) in song.notes(overlapping: from...time) where note.midi == midi && note.start <= time {
            if best == nil || note.start > best!.start { best = note }
        }
        return best?.hand ?? .right
    }

    private func report(_ summary: Summary) {
        // The first form is the one earlier scripts look for; the second adds the mode, score and loops.
        Self.record("finished: wrong=\(summary.wrongCount) hit=\(summary.hitCount) missed=\(summary.missCount) of \(summary.playerNoteCount)")
        let score = String(format: "%.1f", summary.scorePercent)
        Self.record(
            "finished: mode=\(session.settings.mode.name) wrong=\(summary.wrongCount) hit=\(summary.hitCount) "
                + "missed=\(summary.missCount) of \(summary.playerNoteCount) score=\(score) loops=\(session.loopsCompleted)"
        )
    }

    /// One line to the system log and, in a debug build, to standard output.
    private static func record(_ line: String) {
        log.info("\(line, privacy: .public)")
        #if DEBUG
        print("[PianoApp] \(line)")
        #endif
    }

    // MARK: For drawing

    /// "Get ready", "Waiting for you", "Playing", "Paused", "Listening", "Score 87%" or "Finished".
    var statusText: String {
        let settings = session.settings
        if session.isFinished { return "Finished" }
        if awaitingStart { return "Ready" }
        if countdownEnds != nil { return "Get ready" }
        if session.isWaiting { return "Waiting for you" }
        if !isPlaying { return "Paused" }
        switch settings.mode {
        case .wait, .pace: return "Playing"
        case .listen: return "Listening"
        case .inTime: return "Score \(Int(session.scorePercent.rounded()))%"
        }
    }

    /// The keys the song is waiting for, with the hand and finger of the note behind each.
    /// `PracticeSession.pendingKeys` only holds key numbers, so the notes are looked up here.
    var pendingKeys: [PendingKey] {
        let current = session
        guard current.isWaiting else { return [] }
        let wanted = current.pendingKeys
        let time = current.songTime
        var found: [Int: PendingKey] = [:]
        for (index, note) in song.notes(overlapping: time...(time + Self.stepWindow)) {
            guard note.start >= time - 1e-6,
                  wanted.contains(note.midi),
                  found[note.midi] == nil,
                  current.status(ofNote: index) == .upcoming else { continue }
            found[note.midi] = PendingKey(
                midi: note.midi,
                hand: note.hand,
                finger: note.finger,
                showsFinger: showsFinger(forNote: index)
            )
        }
        return found.values.sorted { $0.midi < $1.midi }
    }
}

// MARK: - For the UI tests

extension PracticeModel {
    /// One line with everything the UI tests check, as `name=value` pairs separated by spaces.
    /// `-uitest` shows it as the value of the `test-state` accessibility element.
    var testStateLine: String {
        let current = session
        let settings = current.settings
        let loop = loopBars.map(\.text) ?? "-"
        let flashing = wrongFlashEnds.values.filter { $0 > clock }.count
        let autoHands = Set(autoLit.values).map { $0 == .left ? "L" : "R" }.sorted().joined(separator: ",")
        let sheet: String
        if !sheetRequested {
            sheet = "none"
        } else if let sheetLoad {
            sheet = sheetLoad.ok ? "loaded:\(sheetLoad.mappedNotes ?? 0)" : "failed"
        } else {
            sheet = "loading"
        }
        let fields: [(String, String)] = [
            ("mode", settings.mode.name),
            ("hands", settings.hands.name),
            ("speed", String(format: "%.2f", settings.speed)),
            ("loop", loop),
            ("view", display.name),
            ("songTime", String(format: "%.2f", current.songTime)),
            ("playing", isPlaying ? "true" : "false"),
            ("waiting", current.isWaiting ? "true" : "false"),
            ("finished", current.isFinished ? "true" : "false"),
            ("wrong", "\(current.wrongCount)"),
            ("hit", "\(current.hitCount)"),
            ("missed", "\(current.missCount)"),
            ("keyDowns", "\(keyDownCount)"),
            ("pending", current.pendingKeys.sorted().map(String.init).joined(separator: ",")),
            ("autoLit", "\(autoLit.count)"),
            ("autoHands", autoHands),
            ("wrongFlash", "\(flashing)"),
            ("flashes", "\(wrongFlashesStarted)"),
            ("letters", showNoteLetters ? "on" : "off"),
            ("fingers", showFingerNumbers ? "on" : "off"),
            ("fingerMode", fingerDisplay.rawValue),
            ("sparks", "\(hitMarksStarted)"),
            ("sheet", sheet),
            ("summary", finishedSummary == nil ? "none" : "shown"),
            ("scrubbing", isScrubbing ? "1" : "0"),
            ("rewind", rewindOnMistakes ? "on" : "off"),
            ("rewindMethod", rewindMethod.rawValue),
            ("sustain", sustainAutoNotes ? "on" : "off"),
            ("held", "\(heldKeys.count)"),
            ("countdown", countdownSecondsLeft.map(String.init) ?? "-"),
            ("rewinds", "\(rewindCount)"),
            ("started", awaitingStart ? "false" : "true"),
            ("landing", lastLanding.map { String(format: "%.3f", $0) } ?? "-"),
            ("mic", microphoneStatus.rawValue),
            ("micExpected", microphoneExpected.isEmpty ? "-" : microphoneExpected.sorted().map(String.init).joined(separator: ",")),
            ("micKeys", "\(micKeyCount)"),
            ("early", "\(current.earlyCount)"),
            ("late", "\(current.lateCount)"),
            ("slips", "\(slips.count)"),
            ("mark", newestTimingLabel.map { "\($0.midi):\($0.text.replacingOccurrences(of: " ", with: ""))" } ?? "-"),
            ("message", rewindMessage.map { $0.tooFast ? "too-fast" : "too-slow" } ?? "-"),
            ("worst", worstBarsText),
        ]
        return fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
    }

    /// `worstBars` as `bar:count:kind` joined by commas (`3:4:late,5:1:missed`), or "-".
    private var worstBarsText: String {
        let worst = worstBars
        guard !worst.isEmpty else { return "-" }
        return worst.map { "\($0.bar):\($0.count):\($0.kind.rawValue)" }.joined(separator: ",")
    }
}
