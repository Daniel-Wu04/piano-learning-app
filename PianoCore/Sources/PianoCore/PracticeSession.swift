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
    /// hits / player notes, 0...100.
    public let scorePercent: Double

    public init(wrongCount: Int, hitCount: Int, missCount: Int, playerNoteCount: Int, scorePercent: Double) {
        self.wrongCount = wrongCount
        self.hitCount = hitCount
        self.missCount = missCount
        self.playerNoteCount = playerNoteCount
        self.scorePercent = scorePercent
    }
}

public enum Event: Sendable, Equatable {
    /// The app must sound this key (for notes the player is not playing).
    case autoOn(midi: Int, velocity: Int)
    case autoOff(midi: Int)
    /// The player pressed the right key for this note (index into `Song.notes`).
    case hit(noteIndex: Int)
    case wrong(midi: Int)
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
    public private(set) var wrongCount = 0
    public private(set) var hitCount = 0
    public private(set) var missCount = 0
    public private(set) var loopsCompleted = 0

    /// Notes the player is responsible for (none in `.listen`).
    public var playerNoteCount: Int { playerIndices.count }

    /// hits / player notes, 0...100.
    public var scorePercent: Double {
        guard playerNoteCount > 0 else { return 0 }
        return min(100, max(0, Double(hitCount) / Double(playerNoteCount) * 100))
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

    // Per-note state.
    private var statuses: [NoteStatus]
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

    public init(song: Song, settings: Settings = Settings()) {
        self.song = song
        self.settings = settings
        self.songTime = -settings.leadIn
        self.statuses = Array(repeating: .upcoming, count: song.notes.count)
        rebuildDerived()
        reposition(time: -settings.leadIn, activeFrom: -settings.leadIn, markEarlierAsPast: true)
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

    /// Jumps to `songTime` (not before `-leadIn`). Notes starting before it count as past.
    /// Counters are kept; a finished session becomes playable again.
    public mutating func seek(to songTime: Double) -> [Event] {
        var events = stopAllAuto()
        isFinished = false
        let target = songTime.isFinite ? max(songTime, -settings.leadIn) : -settings.leadIn
        reposition(time: target, activeFrom: target, markEarlierAsPast: true)
        run(budget: 0, into: &events)
        return events
    }

    /// Back to the count-in, with every counter at zero.
    public mutating func restart() -> [Event] {
        let events = stopAllAuto()
        isFinished = false
        wrongCount = 0
        hitCount = 0
        missCount = 0
        loopsCompleted = 0
        reposition(time: -settings.leadIn, activeFrom: -settings.leadIn, markEarlierAsPast: true)
        return events
    }

    /// Changes settings mid-song. A new `mode` or `hands` re-reads the song from the
    /// current time: what was sounding is switched off, notes before now that were not
    /// played count as past, and notes already hit stay hit. Anything else (speed, loop,
    /// lead-in) simply takes effect.
    public mutating func apply(_ newSettings: Settings) -> [Event] {
        let old = settings
        settings = newSettings
        guard newSettings.mode != old.mode || newSettings.hands != old.hands else { return [] }
        var events = stopAllAuto()
        rebuildDerived()
        for index in statuses.indices where statuses[index] == .upcoming && song.notes[index].start < songTime {
            statuses[index] = .past
        }
        resetCursors(activeFrom: songTime)
        run(budget: 0, into: &events)
        return events
    }

    // MARK: Key presses

    private mutating func keyDownWait(_ midi: Int) -> [Event] {
        guard stepCursor < steps.count else { return wrong(midi) }
        let step = steps[stepCursor]
        let reached = songTime >= step.start
        // In `.pace` a quick player presses while the notes are still sliding in: any distance is fine.
        let early = !reached
            && (settings.mode == .pace || step.start - songTime <= Tuning.earlyWindow + Tuning.epsilon)

        let hittable = step.noteIndices.filter {
            statuses[$0] == .upcoming && song.notes[$0].midi == midi
        }
        if !hittable.isEmpty && (reached || early) {
            var events: [Event] = []
            for index in hittable {
                statuses[index] = .hit
                hitCount += 1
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
        return wrong(midi)
    }

    private mutating func keyDownInTime(_ midi: Int) -> [Event] {
        let low = songTime - Tuning.hitWindow - Tuning.epsilon
        let high = songTime + Tuning.hitWindow + Tuning.epsilon
        var best: Int?
        var bestDistance = Double.infinity
        var index = song.firstNoteIndex(startingAtOrAfter: low)
        while index < song.notes.count, song.notes[index].start <= high {
            if isPlayer[index], statuses[index] == .upcoming, song.notes[index].midi == midi {
                let distance = abs(song.notes[index].start - songTime)
                if distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            index += 1
        }
        guard let hitIndex = best else { return wrong(midi) }
        statuses[hitIndex] = .hit
        hitCount += 1
        return [.hit(noteIndex: hitIndex)]
    }

    private mutating func wrong(_ midi: Int) -> [Event] {
        wrongCount += 1
        return [.wrong(midi: midi)]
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
            reposition(time: loop.restart, activeFrom: loop.range.lowerBound, markEarlierAsPast: false)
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
            scorePercent: scorePercent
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
        missCount += 1
        events.append(.missed(noteIndex: index))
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

    /// Puts the session at `time` with every note starting at or after `activeFrom` unplayed.
    /// Notes before `activeFrom` are marked past when `markEarlierAsPast` is true, else left
    /// as they are. Does not touch the counters or switch off sounding notes.
    private mutating func reposition(time: Double, activeFrom: Double, markEarlierAsPast: Bool) {
        songTime = time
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
        stepCursor = steps.firstIndex { $0.start >= time } ?? steps.count
        normaliseStepCursor()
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
