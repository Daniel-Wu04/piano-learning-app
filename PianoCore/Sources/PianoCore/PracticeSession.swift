import Foundation

// MARK: - Settings

/// How a song is played.
public enum PlayMode: Sendable, Equatable {
    /// Song time stops at each step until the player presses its keys.
    case wait
    /// The app plays every note; the player plays nothing.
    case listen
    /// Time never stops; each press is judged against the nearest note of that key.
    case inTime
    /// "My pace": nothing moves by itself; each right press slides the song to the next step.
    case pace
}

/// Which hand(s) the player plays; the other hand's notes are played by the app.
public enum HandSelection: Sendable, Equatable {
    case both, left, right
}

public struct Settings: Sendable, Equatable {
    public static let speedRange: ClosedRange<Double> = 0.25...1.5

    public var mode: PlayMode
    public var hands: HandSelection
    /// Playback speed, clamped to 0.25...1.5.
    public var speed: Double {
        didSet { speed = Settings.clampSpeed(speed) }
    }
    /// Section of the song to repeat, in song seconds.
    public var loop: ClosedRange<Double>?
    /// Seconds of count-in before the song starts (and before a loop restarts, capped at 1 s).
    public var leadIn: Double {
        didSet { leadIn = Settings.clampLeadIn(leadIn) }
    }

    public init(
        mode: PlayMode = .wait,
        hands: HandSelection = .both,
        speed: Double = 1,
        loop: ClosedRange<Double>? = nil,
        leadIn: Double = 2.0
    ) {
        self.mode = mode
        self.hands = hands
        self.speed = Settings.clampSpeed(speed)
        self.loop = loop
        self.leadIn = Settings.clampLeadIn(leadIn)
    }

    private static func clampSpeed(_ value: Double) -> Double {
        guard !value.isNaN else { return 1 }
        return min(max(value, speedRange.lowerBound), speedRange.upperBound)
    }

    private static func clampLeadIn(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0, value)
    }
}

// MARK: - State and events

/// What has happened to one note of the song in the current run.
public enum NoteStatus: Sendable, Equatable {
    /// Still to come (or being played now).
    case upcoming
    /// The player pressed it.
    case hit
    /// `.inTime` only: its time passed without a press.
    case missed
    /// Before the point the run started from (after a seek or a loop restart); never judged.
    case past
}

public struct Summary: Sendable, Equatable {
    public let wrongCount: Int
    public let hitCount: Int
    public let missCount: Int
    public let playerNoteCount: Int
    /// hits / (hits + misses), 0...100: each note counts once, by the player's latest try at it.
    public let scorePercent: Double
    /// Right keys pressed before (early) or after (late) their note's hit window (`Event.offTime`).
    public let earlyCount: Int
    public let lateCount: Int

    public init(
        wrongCount: Int, hitCount: Int, missCount: Int, playerNoteCount: Int, scorePercent: Double,
        earlyCount: Int = 0, lateCount: Int = 0
    ) {
        self.wrongCount = wrongCount
        self.hitCount = hitCount
        self.missCount = missCount
        self.playerNoteCount = playerNoteCount
        self.scorePercent = scorePercent
        self.earlyCount = earlyCount
        self.lateCount = lateCount
    }
}

public enum Event: Sendable, Equatable {
    /// The app must sound this key (for notes the player is not playing).
    case autoOn(midi: Int, velocity: Int)
    case autoOff(midi: Int)
    /// The player pressed the right key for this note (index into `Song.notes`).
    case hit(noteIndex: Int)
    case wrong(midi: Int)
    /// The right key for player note `noteIndex` at the wrong moment: pressed `offset` song seconds
    /// after the note's start (negative: before it), outside its hit window. Not a hit and not a wrong
    /// key: no counter but `earlyCount` / `lateCount` changes, nor the note's status, nor the score.
    case offTime(noteIndex: Int, offset: Double)
    /// `.inTime` only: the note's time passed without a press.
    case missed(noteIndex: Int)
    /// The loop wrapped around to its start.
    case looped
    case finished(Summary)
}

// MARK: - Session

private enum Tuning {
    /// Player notes starting within this many seconds of the step's first note belong to the step.
    static let stepGrouping = 0.03
    /// `.wait`: a key of the next step counts early when that step is at most this far ahead.
    static let earlyWindow = 0.3
    /// `.inTime`: a press hits a note whose start is within this many song seconds.
    static let hitWindow = 0.15
    /// `.inTime`: a right key outside the hit window is early or late (not wrong) when its note starts
    /// at most this many song seconds away (or, late, is still sounding).
    static let offTimeWindow = 0.6
    static let autoVelocity = 80
    /// Absorbs floating-point noise in comparisons against the windows above.
    static let epsilon = 1e-9
    /// A loop restarts at most this long before its start.
    static let loopLeadInCap = 1.0
    /// A loop shorter than this (from restart point to end) is ignored, so a degenerate
    /// loop can never spin forever inside one `advance`.
    static let minimumLoopLength = 0.1
    /// `.pace`: real seconds a slide to the next step takes, so the next note lands at once
    /// however far away it is. A slide shorter than this in song seconds runs at speed 1.
    static let paceGlide = 0.15
    /// `.pace`: a slide passes the other hand's notes in a blink; each sounds at least this many
    /// real seconds so it is heard rather than clicked.
    static let paceMinimumSounding = 0.3
}

/// Every rule of practising a song. No UI, no clocks, no MIDI: time is passed in by
/// `advance(by:)`, key presses by `keyDown` / `keyUp`, and every call returns the events
/// the app has to act on.
public struct PracticeSession: Sendable {
    public let song: Song
    public private(set) var settings: Settings
    /// Song seconds. Starts at `-leadIn`.
    public private(set) var songTime: Double
    public private(set) var isFinished = false
    /// Every wrong key since the start or the last `restart()`.
    public private(set) var wrongCount = 0
    /// Notes the player is responsible for now (current mode and hands) whose latest try was a hit.
    public private(set) var hitCount = 0
    /// Notes the player is responsible for now whose latest try was a miss (`.inTime`).
    public private(set) var missCount = 0
    /// Right keys pressed before their note's hit window (`Event.offTime` with a negative offset), and
    /// after it, since the start or the last `restart()`. Kept across seeks and loops, like `wrongCount`.
    public private(set) var earlyCount = 0
    public private(set) var lateCount = 0
    public private(set) var loopsCompleted = 0

    /// Notes the player is responsible for (none in `.listen`).
    public var playerNoteCount: Int { playerIndices.count }

    /// hits / (hits + misses), 0...100, and 0 while both are 0. Each note counts once, by the
    /// player's latest try at it, out of the notes played through: a note played again after a
    /// seek or a loop wrap replaces its earlier result instead of adding another one.
    public var scorePercent: Double {
        let tried = hitCount + missCount
        guard tried > 0 else { return 0 }
        return min(100, max(0, Double(hitCount) / Double(tried) * 100))
    }

    /// `.wait` and `.pace` only: song time is stopped at a step the player has not finished.
    public var isWaiting: Bool {
        guard settings.mode == .wait || settings.mode == .pace, !isFinished, stepCursor < steps.count else { return false }
        return songTime >= steps[stepCursor].start
    }

    /// Keys the player must press now (empty unless `isWaiting`).
    public var pendingKeys: Set<Int> {
        guard isWaiting else { return [] }
        var keys = Set<Int>()
        for index in steps[stepCursor].noteIndices where statuses[index] == .upcoming {
            keys.insert(song.notes[index].midi)
        }
        return keys
    }

    /// What has happened to a note so far, for colouring it on screen.
    public func status(ofNote index: Int) -> NoteStatus {
        statuses.indices.contains(index) ? statuses[index] : .past
    }

    /// The MIDI numbers the player has to press in the next `count` steps (what a listener is told
    /// to expect). Read-only: it changes nothing.
    ///
    /// - A step counts when it still holds a note the player has not played (`.upcoming`), and only
    ///   those notes' keys are returned. Only the hand(s) the player plays.
    /// - `.wait` and `.pace`: counting starts at the step the song waits for or slides to.
    /// - `.inTime`: counting starts at the first step holding an `.upcoming` note that starts at or
    ///   after `songTime` minus the hit window (0.15 s), so a note just missed drops out.
    /// - `.listen`, a finished session, or `count <= 0`: the empty set.
    /// - With a usable loop, steps starting at or after its end never count. When fewer than `count`
    ///   steps are left before the loop's end, the rest are the first steps starting at or after the
    ///   loop's start, whatever their status (they are played again after the wrap), stopping before
    ///   the first step already counted.
    public func expectedKeys(steps count: Int) -> Set<Int> {
        guard count > 0, !isFinished else { return [] }
        let first: Int
        switch settings.mode {
        case .listen:
            return []
        case .wait, .pace:
            first = stepCursor
        case .inTime:
            // The same bound a press is judged against (`keyDownInTime`).
            let from = songTime - Tuning.hitWindow - Tuning.epsilon
            // Steps are sorted by start and a step's notes start at most `stepGrouping` after it, so
            // no step starting before `from - stepGrouping` can hold a note at or after `from`.
            var low = 0
            var high = steps.count
            while low < high {
                let mid = (low + high) / 2
                if steps[mid].start < from - Tuning.stepGrouping - Tuning.epsilon {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            var index = low
            while index < steps.count, !steps[index].noteIndices.contains(where: {
                statuses[$0] == .upcoming && song.notes[$0].start >= from
            }) {
                index += 1
            }
            first = index
        }
        let loop = effectiveLoop?.range
        let end = loop?.upperBound ?? .infinity
        var keys = Set<Int>()
        var counted = 0
        var firstCounted: Int?
        var index = first
        while counted < count, index < steps.count, steps[index].start < end {
            let upcoming = steps[index].noteIndices.filter { statuses[$0] == .upcoming }
            if !upcoming.isEmpty {
                for noteIndex in upcoming { keys.insert(song.notes[noteIndex].midi) }
                counted += 1
                if firstCounted == nil { firstCounted = index }
            }
            index += 1
        }
        // After the wrap: the loop's first steps, played again whatever their status now.
        if let loop, counted < count {
            let stop = firstCounted ?? steps.count
            var wrapped = steps.firstIndex { $0.start >= loop.lowerBound } ?? steps.count
            while counted < count, wrapped < stop, wrapped < steps.count, steps[wrapped].start < end {
                for noteIndex in steps[wrapped].noteIndices { keys.insert(song.notes[noteIndex].midi) }
                counted += 1
                wrapped += 1
            }
        }
        return keys
    }

    // Per-note state.
    private var statuses: [NoteStatus]
    /// The player's latest try at each note. A seek, a loop wrap or a settings change keeps it (the
    /// next try replaces it); `restart()` clears it. `hitCount` and `missCount` are counted from it.
    private var latest: [LatestTry]
    /// Song time from which keys are judged as usual: where the last repositioning landed. Before
    /// it (a count-in, a run-up, a loop's lead-in) keys are forgiving, see `keysAreForgiven`.
    private var judgedFrom: Double
    // Derived from `settings.mode` / `settings.hands`.
    private var isPlayer: [Bool] = []
    private var playerIndices: [Int] = []
    private var autoIndices: [Int] = []
    private var steps: [Step] = []
    // Positions of the next thing to look at.
    private var stepCursor = 0
    private var autoCursor = 0
    private var missCursor = 0
    /// key -> index of the auto note currently sounding on it.
    private var sounding: [Int: Int] = [:]
    /// key -> `paceClock` when the auto note sounding on it started. Only `.pace` reads it.
    private var soundingSince: [Int: Double] = [:]
    /// `.pace`: real seconds passed in `advance` calls. Song time no longer follows real time
    /// there, so the minimum sounding time of the other hand's notes is measured on this.
    private var paceClock = 0.0
    /// `.pace`: the song time the current slide heads for, and its speed in song seconds per
    /// real second. Nil when a new slide has to start (the session was repositioned).
    private var glideTarget: Double?
    private var glideRate = 1.0

    private struct Step: Sendable {
        /// Start of the step's first note.
        let start: Double
        let noteIndices: [Int]
    }

    private enum LatestTry: Sendable {
        case none, hit, missed
    }

    public init(song: Song, settings: Settings = Settings()) {
        self.song = song
        self.settings = settings
        self.songTime = -settings.leadIn
        self.statuses = Array(repeating: .upcoming, count: song.notes.count)
        self.latest = Array(repeating: .none, count: song.notes.count)
        self.judgedFrom = -settings.leadIn
        rebuildDerived()
        reposition(
            time: -settings.leadIn,
            activeFrom: -settings.leadIn,
            judgedFrom: songJudgedFrom,
            markEarlierAsPast: true
        )
    }

    // MARK: Driving the session

    /// Lets `realSeconds` of real time pass. Song time moves by `realSeconds * speed`
    /// unless a rule stops it (a step waiting for the player, the end of the song).
    /// In `.pace` speed plays no part: song time slides to the next step to press instead.
    public mutating func advance(by realSeconds: Double) -> [Event] {
        guard !isFinished else { return [] }
        var events: [Event] = []
        let real = realSeconds.isFinite ? max(0, realSeconds) : 0
        if settings.mode == .pace {
            runPace(realSeconds: real, into: &events)
        } else {
            run(budget: real * settings.speed, into: &events)
        }
        return events
    }

    /// A key pressed. Before the place the song last landed on (the count-in, the run-up of a seek,
    /// a loop's lead-in) a key that hits nothing is forgiven rather than wrong, and in `.wait` a key
    /// of the next step hits however far ahead that step is. With a loop, notes starting at or
    /// after its end are never judged.
    public mutating func keyDown(_ midi: Int) -> [Event] {
        guard !isFinished else { return [] }
        switch settings.mode {
        case .listen: return []
        case .wait, .pace: return keyDownWait(midi)
        case .inTime: return keyDownInTime(midi)
        }
    }

    /// Releasing a key never changes anything: holding is not checked.
    public mutating func keyUp(_ midi: Int) -> [Event] {
        []
    }

    /// Jumps to the landing `songTime` (not before `-leadIn`; a value that is not finite is
    /// `-leadIn`), with the song `runUp` song seconds before it so the notes fall in (not before
    /// `-leadIn` either; a `runUp` that is negative or not finite is 0).
    ///
    /// - A landing inside a chord (a note of either hand starts up to `stepGrouping` before it)
    ///   moves back to that earliest note, so the whole chord is still to play.
    /// - Notes starting before the landing count as past: the app does not play them and the
    ///   player is not asked for them. Nothing sounds in the run-up, and keys there are forgiving.
    /// - With a usable loop, a landing at or after the loop's end goes to the loop's restart point
    ///   instead (landing on the loop's start, `runUp` ignored), without a `.looped` event.
    ///
    /// Counters are kept; a finished session becomes playable again.
    public mutating func seek(to songTime: Double, runUp: Double = 0) -> [Event] {
        var events = stopAllAuto()
        isFinished = false
        let landing = songTime.isFinite ? max(songTime, -settings.leadIn) : -settings.leadIn
        if let loop = effectiveLoop, landing >= loop.range.upperBound {
            reposition(
                time: loop.restart,
                activeFrom: loop.range.lowerBound,
                judgedFrom: loop.range.lowerBound,
                markEarlierAsPast: true
            )
        } else {
            let chordLanding = chordStart(at: landing)
            let lead = runUp.isFinite ? max(runUp, 0) : 0
            reposition(
                time: max(chordLanding - lead, -settings.leadIn),
                activeFrom: chordLanding,
                judgedFrom: chordLanding,
                markEarlierAsPast: true
            )
        }
        run(budget: 0, into: &events)
        return events
    }

    /// Back to the count-in, with every counter and every note's latest result cleared. With a
    /// usable loop, back to the loop's restart point instead (as a seek past the loop's end).
    public mutating func restart() -> [Event] {
        let events = stopAllAuto()
        isFinished = false
        wrongCount = 0
        latest = Array(repeating: .none, count: song.notes.count)
        hitCount = 0
        missCount = 0
        earlyCount = 0
        lateCount = 0
        loopsCompleted = 0
        if let loop = effectiveLoop {
            reposition(
                time: loop.restart,
                activeFrom: loop.range.lowerBound,
                judgedFrom: loop.range.lowerBound,
                markEarlierAsPast: true
            )
        } else {
            reposition(
                time: -settings.leadIn,
                activeFrom: -settings.leadIn,
                judgedFrom: songJudgedFrom,
                markEarlierAsPast: true
            )
        }
        return events
    }

    /// Changes settings mid-song. A new `mode` or `hands` re-reads the song from the
    /// current time: what was sounding is switched off, notes before now that were not
    /// played count as past, and notes already hit stay hit. `hitCount` and `missCount` then
    /// count only the notes the player is responsible for under the new settings. Anything else
    /// (speed, loop, lead-in) simply takes effect.
    public mutating func apply(_ newSettings: Settings) -> [Event] {
        let old = settings
        settings = newSettings
        guard newSettings.mode != old.mode || newSettings.hands != old.hands else { return [] }
        var events = stopAllAuto()
        rebuildDerived()
        recountLatest()
        for index in statuses.indices where statuses[index] == .upcoming && song.notes[index].start < songTime {
            statuses[index] = .past
        }
        resetCursors(activeFrom: songTime)
        run(budget: 0, into: &events)
        return events
    }

    // MARK: Key presses

    private mutating func keyDownWait(_ midi: Int) -> [Event] {
        // With a loop, a step at or after the loop's end is never judged, and nor is a key once no
        // step is left: the loop comes round before either is due.
        let loopEnd = effectiveLoop?.range.upperBound
        guard stepCursor < steps.count else { return loopEnd == nil ? wrong(midi) : [] }
        let step = steps[stepCursor]
        if let loopEnd, step.start >= loopEnd { return [] }
        let reached = songTime >= step.start
        // In `.pace` a quick player presses while the notes are still sliding in: any distance is fine.
        // So it is before the landing (count-in, run-up), where the player gets ready for the first step.
        let early = !reached
            && (settings.mode == .pace || keysAreForgiven
                || step.start - songTime <= Tuning.earlyWindow + Tuning.epsilon)

        let hittable = step.noteIndices.filter {
            statuses[$0] == .upcoming && song.notes[$0].midi == midi
        }
        if !hittable.isEmpty && (reached || early) {
            var events: [Event] = []
            for index in hittable {
                statuses[index] = .hit
                setLatest(index, .hit)
                events.append(.hit(noteIndex: index))
            }
            normaliseStepCursor()
            run(budget: 0, into: &events)
            return events
        }

        let alreadyHit = step.noteIndices.contains {
            statuses[$0] == .hit && song.notes[$0].midi == midi
        }
        if alreadyHit { return [] }
        // A key of the step waited for, pressed too long before the step to count: early, not wrong.
        if let index = hittable.first, !reached {
            earlyCount += 1
            return [.offTime(noteIndex: index, offset: songTime - step.start)]
        }
        return wrong(midi)
    }

    private mutating func keyDownInTime(_ midi: Int) -> [Event] {
        let low = songTime - Tuning.hitWindow - Tuning.epsilon
        let high = songTime + Tuning.hitWindow + Tuning.epsilon
        // With a loop, a note starting at or after the loop's end is never a candidate.
        let loopEnd = effectiveLoop?.range.upperBound ?? .infinity
        var best: Int?
        var bestDistance = Double.infinity
        var index = song.firstNoteIndex(startingAtOrAfter: low)
        while index < song.notes.count, song.notes[index].start <= high, song.notes[index].start < loopEnd {
            if isPlayer[index], statuses[index] == .upcoming, song.notes[index].midi == midi {
                let distance = abs(song.notes[index].start - songTime)
                if distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            index += 1
        }
        guard let hitIndex = best else { return offTimeInTime(midi) ?? wrong(midi) }
        statuses[hitIndex] = .hit
        setLatest(hitIndex, .hit)
        return [.hit(noteIndex: hitIndex)]
    }

    /// `.inTime`, a key that hit nothing: the right key for a player note just outside its hit window.
    /// Late: a note not hit (`.missed` or `.upcoming`) that started more than `hitWindow` ago and at
    /// most `offTimeWindow` ago, or is still sounding. Early: an `.upcoming` note starting more than
    /// `hitWindow` and at most `offTimeWindow` from now. The nearest start wins, a tie the late one.
    /// The note keeps its status. Nil when there is no such note, and before the landing (where the
    /// key is forgiven, as any key that hits nothing).
    private mutating func offTimeInTime(_ midi: Int) -> [Event]? {
        guard !keysAreForgiven else { return nil }
        let loopEnd = effectiveLoop?.range.upperBound ?? .infinity
        let outsideHit = Tuning.hitWindow + Tuning.epsilon
        let window = Tuning.offTimeWindow + Tuning.epsilon
        var best: Int?
        var bestDistance = Double.infinity
        // A late note may be a long one that started long ago and still sounds.
        var index = song.firstNoteIndex(startingAtOrAfter: songTime - max(window, song.maxNoteDuration + Tuning.epsilon))
        // In start order, so every late candidate comes before every early one: a later candidate
        // replaces the best only when it is strictly nearer, and a tie stays with the late one.
        while index < song.notes.count, song.notes[index].start <= songTime + window, song.notes[index].start < loopEnd {
            let note = song.notes[index]
            let candidate = index
            index += 1
            guard isPlayer[candidate], note.midi == midi else { continue }
            let offset = songTime - note.start
            let status = statuses[candidate]
            let late = offset > outsideHit && (status == .missed || status == .upcoming)
                && (offset <= window || songTime <= note.end + Tuning.epsilon)
            let early = -offset > outsideHit && -offset <= window && status == .upcoming
            guard late || early else { continue }
            if abs(offset) < bestDistance - Tuning.epsilon {
                best = candidate
                bestDistance = abs(offset)
            }
        }
        guard let best else { return nil }
        let offset = songTime - song.notes[best].start
        if offset < 0 {
            earlyCount += 1
        } else {
            lateCount += 1
        }
        return [.offTime(noteIndex: best, offset: offset)]
    }

    /// A key that hits nothing: wrong, except before the landing, where it is forgiven.
    private mutating func wrong(_ midi: Int) -> [Event] {
        guard !keysAreForgiven else { return [] }
        wrongCount += 1
        return [.wrong(midi: midi)]
    }

    /// Before the place the song last landed on (count-in, run-up, a loop's lead-in).
    private var keysAreForgiven: Bool {
        songTime < judgedFrom
    }

    /// Where judging starts after `init` and a `restart()` without a loop: the start of the song's
    /// first note or 0, whichever is earlier.
    private var songJudgedFrom: Double {
        min(song.notes.first?.start ?? 0, 0)
    }

    // MARK: Time

    /// Moves song time forward by up to `budget` song seconds, stopping at every event time
    /// in between so events come out in song-time order.
    private mutating func run(budget: Double, into events: inout [Event]) {
        guard !isFinished else { return }
        var remaining = budget
        while true {
            resolve(into: &events)
            if isFinished || isWaiting || remaining <= 0 { return }
            if let next = nextEventTime(), next - songTime <= remaining {
                remaining -= next - songTime
                songTime = next
            } else {
                songTime += remaining
                remaining = 0
            }
        }
    }

    /// `.pace`: lets `realSeconds` of real time pass while song time slides towards the glide
    /// target. Stops at every song event on the way and at every moment an auto note's minimum
    /// sounding time ends, so events come out in the order they happen. Real time keeps counting
    /// while the song stands still, because held auto notes still have to be let go.
    private mutating func runPace(realSeconds: Double, into events: inout [Event]) {
        var realLeft = realSeconds
        while true {
            resolve(into: &events)
            if isFinished || realLeft <= 0 { return }
            let rate = paceRate()
            // The glide target is itself one of the event times, so stopping at the next event
            // never lets the song run past it.
            let next = rate > 0 ? nextEventTime() : nil
            var step = realLeft
            var landsOnNext = false
            // The epsilon lets a slide cut into frames still land exactly on its target.
            if let next, (next - songTime) / rate <= step + Tuning.epsilon {
                step = (next - songTime) / rate
                landsOnNext = true
            }
            if let held = nextMinimumSoundingEnd, held - paceClock < step {
                step = held - paceClock
                landsOnNext = false
            }
            paceClock += step
            realLeft -= step
            if let next {
                songTime = landsOnNext ? next : min(songTime + step * rate, next)
            }
        }
    }

    /// `.pace`: the song time the song slides towards: the next step with a key still to press,
    /// or the loop's end (a step past it is never reached) or the song's end.
    private var paceTarget: Double {
        let stepStart = stepCursor < steps.count ? steps[stepCursor].start : nil
        if let loop = effectiveLoop {
            return min(stepStart ?? .infinity, loop.range.upperBound)
        }
        return stepStart ?? song.endTime
    }

    /// `.pace`: song seconds per real second now, 0 while the song stands at its target. A new
    /// target starts a new slide, whose speed is fixed so it takes `paceGlide` real seconds.
    private mutating func paceRate() -> Double {
        let target = paceTarget
        if glideTarget != target {
            glideTarget = target
            glideRate = max((target - songTime) / Tuning.paceGlide, 1)
        }
        return songTime < target ? glideRate : 0
    }

    /// `.pace`: the earliest `paceClock` time at which a sounding auto note's minimum sounding ends,
    /// when one is still to come.
    private var nextMinimumSoundingEnd: Double? {
        soundingSince.values
            .map { $0 + Tuning.paceMinimumSounding }
            .filter { $0 > paceClock + Tuning.epsilon }
            .min()
    }

    /// `.pace`: whether the auto note on `midi` has sounded its minimum time. Always true in the
    /// other modes, where a note ends with its song time only.
    private func hasSoundedLongEnough(_ midi: Int) -> Bool {
        guard settings.mode == .pace, let since = soundingSince[midi] else { return true }
        return paceClock - since >= Tuning.paceMinimumSounding - Tuning.epsilon
    }

    /// Everything that is due at the current song time.
    private mutating func resolve(into events: inout [Event]) {
        flushDueMisses(into: &events)

        while let loop = effectiveLoop, songTime >= loop.range.upperBound {
            flushMisses(startingBefore: loop.range.upperBound, into: &events)
            events.append(contentsOf: stopAllAuto())
            events.append(.looped)
            loopsCompleted += 1
            reposition(
                time: loop.restart,
                activeFrom: loop.range.lowerBound,
                judgedFrom: loop.range.lowerBound,
                markEarlierAsPast: false
            )
        }

        releaseEndedAutoNotes(into: &events)
        startDueAutoNotes(into: &events)
        releaseEndedAutoNotes(into: &events)

        // In `.pace` a note started by the last slide still gets its minimum sounding time.
        let holdingANote = sounding.keys.contains { !hasSoundedLongEnough($0) }
        if effectiveLoop == nil, songTime >= song.endTime, !isWaiting, !holdingANote {
            finish(into: &events)
        }
    }

    /// The nearest time after `songTime` at which something happens.
    private func nextEventTime() -> Double? {
        var next = Double.infinity
        func consider(_ time: Double) {
            if time > songTime && time < next { next = time }
        }
        for noteIndex in sounding.values {
            consider(song.notes[noteIndex].end)
        }
        if autoCursor < autoIndices.count {
            consider(song.notes[autoIndices[autoCursor]].start)
        }
        if settings.mode == .wait || settings.mode == .pace, stepCursor < steps.count {
            consider(steps[stepCursor].start)
        }
        if let loop = effectiveLoop {
            consider(loop.range.upperBound)
        } else {
            consider(song.endTime)
        }
        return next.isFinite ? next : nil
    }

    /// The loop to use, with the time to restart from, or nil when there is no usable loop.
    private var effectiveLoop: (range: ClosedRange<Double>, restart: Double)? {
        guard let loop = settings.loop else { return nil }
        let restart = max(loop.lowerBound - min(settings.leadIn, Tuning.loopLeadInCap), -settings.leadIn)
        guard loop.upperBound - restart >= Tuning.minimumLoopLength else { return nil }
        return (loop, restart)
    }

    private mutating func finish(into events: inout [Event]) {
        flushMisses(startingBefore: .infinity, into: &events)
        events.append(contentsOf: stopAllAuto())
        isFinished = true
        events.append(.finished(Summary(
            wrongCount: wrongCount,
            hitCount: hitCount,
            missCount: missCount,
            playerNoteCount: playerNoteCount,
            scorePercent: scorePercent,
            earlyCount: earlyCount,
            lateCount: lateCount
        )))
    }

    // MARK: Auto notes

    private mutating func startDueAutoNotes(into events: inout [Event]) {
        while autoCursor < autoIndices.count {
            let index = autoIndices[autoCursor]
            let note = song.notes[index]
            if note.start > songTime { break }
            autoCursor += 1
            // A note the player already hit before changing hands is not sounded again.
            if statuses[index] == .hit { continue }
            if sounding[note.midi] != nil {
                events.append(.autoOff(midi: note.midi))
            }
            sounding[note.midi] = index
            soundingSince[note.midi] = paceClock
            events.append(.autoOn(midi: note.midi, velocity: Tuning.autoVelocity))
        }
    }

    private mutating func releaseEndedAutoNotes(into events: inout [Event]) {
        let ended = sounding
            .filter { song.notes[$0.value].end <= songTime && hasSoundedLongEnough($0.key) }
            .sorted { a, b in
                let endA = song.notes[a.value].end
                let endB = song.notes[b.value].end
                return endA != endB ? endA < endB : a.key < b.key
            }
        for entry in ended {
            sounding[entry.key] = nil
            soundingSince[entry.key] = nil
            events.append(.autoOff(midi: entry.key))
        }
    }

    private mutating func stopAllAuto() -> [Event] {
        let keys = sounding.keys.sorted()
        sounding.removeAll()
        soundingSince.removeAll()
        return keys.map { Event.autoOff(midi: $0) }
    }

    // MARK: Misses (`.inTime`)

    /// Notes whose start is more than the hit window in the past and were not hit.
    private mutating func flushDueMisses(into events: inout [Event]) {
        guard settings.mode == .inTime else { return }
        while missCursor < playerIndices.count {
            let index = playerIndices[missCursor]
            if songTime - song.notes[index].start <= Tuning.hitWindow + Tuning.epsilon { break }
            missCursor += 1
            markMissed(index, into: &events)
        }
    }

    /// Marks every unhit player note starting before `bound` as missed, without waiting
    /// for its window to pass (used when a loop wraps or the song ends).
    private mutating func flushMisses(startingBefore bound: Double, into events: inout [Event]) {
        guard settings.mode == .inTime else { return }
        while missCursor < playerIndices.count {
            let index = playerIndices[missCursor]
            if song.notes[index].start >= bound { break }
            missCursor += 1
            markMissed(index, into: &events)
        }
    }

    private mutating func markMissed(_ index: Int, into events: inout [Event]) {
        guard statuses[index] == .upcoming else { return }
        statuses[index] = .missed
        setLatest(index, .missed)
        events.append(.missed(noteIndex: index))
    }

    // MARK: Score

    /// Records the player's latest try at a note, keeping `hitCount` and `missCount` in step.
    private mutating func setLatest(_ index: Int, _ result: LatestTry) {
        let old = latest[index]
        guard old != result else { return }
        latest[index] = result
        guard isPlayer[index] else { return }
        count(old, by: -1)
        count(result, by: 1)
    }

    private mutating func count(_ result: LatestTry, by amount: Int) {
        switch result {
        case .hit: hitCount += amount
        case .missed: missCount += amount
        case .none: break
        }
    }

    /// Counts `hitCount` and `missCount` again over the notes the player is responsible for now.
    private mutating func recountLatest() {
        hitCount = playerIndices.filter { latest[$0] == .hit }.count
        missCount = playerIndices.filter { latest[$0] == .missed }.count
    }

    // MARK: Derived state

    private func isPlayerNote(_ note: Note) -> Bool {
        switch settings.mode {
        case .listen: return false
        case .wait, .inTime, .pace:
            switch settings.hands {
            case .both: return true
            case .left: return note.hand == .left
            case .right: return note.hand == .right
            }
        }
    }

    /// Recomputes which notes are the player's, and the steps, from the settings.
    private mutating func rebuildDerived() {
        let notes = song.notes
        isPlayer = notes.map { isPlayerNote($0) }
        playerIndices = notes.indices.filter { isPlayer[$0] }
        autoIndices = notes.indices.filter { !isPlayer[$0] }

        steps = []
        var position = 0
        while position < playerIndices.count {
            let first = playerIndices[position]
            let anchor = notes[first].start
            var members = [first]
            position += 1
            while position < playerIndices.count,
                  notes[playerIndices[position]].start - anchor <= Tuning.stepGrouping + Tuning.epsilon {
                members.append(playerIndices[position])
                position += 1
            }
            steps.append(Step(start: anchor, noteIndices: members))
        }
    }

    /// Puts the session at `time` with every note starting at or after `activeFrom` unplayed, and
    /// keys judged as usual from `judgedFrom` on. Notes before `activeFrom` are marked past when
    /// `markEarlierAsPast` is true, else left as they are. Does not touch the counters or the
    /// notes' latest results, or switch off sounding notes.
    private mutating func reposition(time: Double, activeFrom: Double, judgedFrom: Double, markEarlierAsPast: Bool) {
        songTime = time
        self.judgedFrom = judgedFrom
        let firstActive = song.firstNoteIndex(startingAtOrAfter: activeFrom)
        if markEarlierAsPast {
            for index in 0..<firstActive { statuses[index] = .past }
        }
        for index in firstActive..<statuses.count { statuses[index] = .upcoming }
        resetCursors(activeFrom: activeFrom)
    }

    /// Points the auto-note, miss and step cursors at the first things starting at or after `time`.
    /// Every repositioning (init, seek, restart, a re-reading `apply`, a loop wrap) comes through
    /// here, and each one starts a new `.pace` slide from the new place.
    private mutating func resetCursors(activeFrom time: Double) {
        glideTarget = nil
        autoCursor = firstPosition(in: autoIndices, startingAtOrAfter: time)
        missCursor = firstPosition(in: playerIndices, startingAtOrAfter: time)
        // The step to wait for is the first one with a note still to play at or after `time`, even
        // when the step's first note starts a hair before it (a chord spread over a few ms).
        let notes = song.notes
        let statuses = statuses
        stepCursor = steps.firstIndex { step in
            step.noteIndices.contains { statuses[$0] == .upcoming && notes[$0].start >= time }
        } ?? steps.count
        normaliseStepCursor()
    }

    /// `seek`: a landing inside a chord moves to the chord's first note: the earliest note of either
    /// hand starting less than `stepGrouping` (or exactly that) before `landing`, else `landing`.
    /// One look back, no chaining.
    private func chordStart(at landing: Double) -> Double {
        let index = song.firstNoteIndex(startingAtOrAfter: landing - Tuning.stepGrouping - Tuning.epsilon)
        guard index < song.notes.count, song.notes[index].start < landing else { return landing }
        return song.notes[index].start
    }

    /// Skips steps with nothing left to press, so `stepCursor` is the next step to wait for.
    private mutating func normaliseStepCursor() {
        while stepCursor < steps.count,
              !steps[stepCursor].noteIndices.contains(where: { statuses[$0] == .upcoming }) {
            stepCursor += 1
        }
    }

    /// Binary search: first position in `indices` (note indices sorted by start) whose note
    /// starts at or after `time`.
    private func firstPosition(in indices: [Int], startingAtOrAfter time: Double) -> Int {
        var low = 0
        var high = indices.count
        while low < high {
            let mid = (low + high) / 2
            if song.notes[indices[mid]].start < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}
