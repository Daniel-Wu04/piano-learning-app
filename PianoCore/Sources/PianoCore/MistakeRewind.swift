import Foundation

/// Where "Rewind on mistakes" sends the song. The player picks one in the Practice panel.
public enum RewindMethod: String, Sendable, CaseIterable {
    /// The start of the step two before the one the player got stuck on.
    case twoNotesBack = "notes"
    /// The start of the bar the first wrong key was in.
    case barStart = "bar"
    /// The last long-held note before the trouble, or the bar start when there is none close enough.
    case lastLongNote = "long"
    /// Five song seconds before the third wrong key, then the start of that bar.
    case fiveSeconds = "5s"
}

/// The rule behind "Rewind on mistakes". Pure arithmetic: no clocks, no UI types.
///
/// Three wrong keys within three seconds of real time (first to third) send the song back, to a
/// place the chosen `RewindMethod` works out, followed by a three second countdown. This type keeps
/// the record of recent wrong keys and works out where the song lands; the app supplies the real
/// time and does the jump.
public struct MistakeRewind: Sendable, Equatable {
    /// Wrong keys that trigger a rewind.
    public static let wrongKeysNeeded = 3
    /// Real seconds, first wrong key to last, in which they have to fall.
    public static let window = 3.0
    /// How far back `RewindMethod.fiveSeconds` goes, in song seconds (before moving on to the start of that bar).
    public static let rewindSeconds = 5.0
    /// Real seconds of countdown after a rewind.
    public static let countdownSeconds = 3.0

    /// Notes starting within this many seconds of a step's first note belong to the step (the same
    /// grouping `PracticeSession` uses for what Wait for me waits for).
    private static let stepGrouping = 0.03
    /// Absorbs floating-point noise in the grouping comparison.
    private static let epsilon = 1e-9
    /// The player pressed a key a little after its step started and was still stuck on that step:
    /// the latest step this far (or less) before the first wrong key is the trouble step.
    private static let troubleLead = 0.15
    /// A note is long when it is at least this many times the typical note length.
    private static let longFactor = 2.0
    /// A long note further back than this many song seconds before the first wrong key is too old
    /// to be the "hard section"'s lead-in.
    private static let longLookBack = 8.0

    /// One wrong key: when it happened (real seconds) and where the song was (song seconds).
    private struct Wrong: Sendable, Equatable {
        var time: Double
        var songTime: Double
    }

    /// The wrong keys still inside the window.
    private var wrongs: [Wrong] = []

    public init() {}

    /// Notes a wrong key at real time `now`, with the song at `songTime`. Returns, when it is the
    /// third within the window, the song time of the first of those three; the record is then
    /// cleared, so the next rewind needs three new wrong keys. Returns nil otherwise.
    /// A `now` or `songTime` that is not a finite number is ignored (returns nil).
    public mutating func recordWrong(at now: Double, songTime: Double) -> Double? {
        guard now.isFinite, songTime.isFinite else { return nil }
        wrongs.removeAll { abs(now - $0.time) > Self.window }
        wrongs.append(Wrong(time: now, songTime: songTime))
        guard wrongs.count >= Self.wrongKeysNeeded else { return nil }
        let first = wrongs[wrongs.count - Self.wrongKeysNeeded].songTime
        wrongs.removeAll()
        return first
    }

    /// Forgets every wrong key noted so far.
    public mutating func reset() {
        wrongs.removeAll()
    }

    // MARK: Landing

    /// Where a rewind lands, in song seconds.
    ///
    /// - `firstWrong`: the song time of the first of the three wrong keys.
    /// - `songTime`: the song time at the third; the landing is never later than this.
    /// - `bars`: the bar starts; they need not be sorted.
    /// - `songNotes`: every note of the song, for what counts as a long note.
    /// - `playerNotes`: the notes the player plays under the current mode and hands; they need not be sorted.
    /// - `notBefore`: the loop's start when a loop is on; the landing is never earlier.
    ///
    /// Values that are not finite are ignored.
    public static func landing(
        _ method: RewindMethod,
        firstWrong: Double,
        songTime: Double,
        bars: [Double],
        songNotes: [Note],
        playerNotes: [Note],
        notBefore: Double?
    ) -> Double {
        let raw: Double
        switch method {
        case .fiveSeconds:
            raw = target(from: songTime, bars: bars, notBefore: nil)
        case .barStart:
            raw = barStart(atOrBefore: firstWrong, bars: bars)
        case .twoNotesBack:
            let steps = groupSteps(of: playerNotes)
            raw = steps.isEmpty ? 0 : steps[max(troubleIndex(in: steps, firstWrong: firstWrong) - 2, 0)].start
        case .lastLongNote:
            raw = lastLongStart(firstWrong: firstWrong, bars: bars, songNotes: songNotes, playerNotes: playerNotes)
        }
        var landing = raw
        if let notBefore, notBefore.isFinite {
            landing = max(landing, notBefore)
        }
        return min(landing, songTime)
    }

    /// Where a `fiveSeconds` rewind from `songTime` lands: `rewindSeconds` earlier, then the latest
    /// bar start at or before that moment, or 0 when there is none. `notBefore` (the loop's start,
    /// when a loop is on) is a floor. `bars` need not be sorted.
    public static func target(from songTime: Double, bars: [Double], notBefore: Double?) -> Double {
        var landing = barStart(atOrBefore: songTime - rewindSeconds, bars: bars)
        if let notBefore, notBefore.isFinite {
            landing = max(landing, notBefore)
        }
        return landing
    }

    /// The latest bar start at or before `time`, or 0 when there is none.
    private static func barStart(atOrBefore time: Double, bars: [Double]) -> Double {
        var landing = 0.0
        var found = false
        for bar in bars where bar.isFinite && bar <= time {
            if !found || bar > landing {
                landing = bar
                found = true
            }
        }
        return landing
    }

    /// A group of player notes pressed together: where it starts, and the longest note in it.
    private struct Step {
        var start: Double
        var longest: Double
    }

    /// The player's notes grouped into steps, in time order.
    private static func groupSteps(of notes: [Note]) -> [Step] {
        var steps: [Step] = []
        for note in notes.filter({ $0.start.isFinite }).sorted(by: { $0.start < $1.start }) {
            let length = note.dur.isFinite ? note.dur : 0
            if let last = steps.last, note.start - last.start <= stepGrouping + epsilon {
                steps[steps.count - 1].longest = max(last.longest, length)
            } else {
                steps.append(Step(start: note.start, longest: length))
            }
        }
        return steps
    }

    /// The index of the trouble step: the latest step starting within `troubleLead` before the first
    /// wrong key (or at it); when there is none, the first step starting after it; when there is
    /// none either, `steps.count`. The latest, not the earliest: where two steps start less than
    /// `troubleLead` apart, the player is stuck on the later one.
    private static func troubleIndex(in steps: [Step], firstWrong: Double) -> Int {
        if let stuck = steps.lastIndex(where: { $0.start >= firstWrong - troubleLead && $0.start <= firstWrong }) {
            return stuck
        }
        return steps.firstIndex { $0.start > firstWrong } ?? steps.count
    }

    /// The start of the latest step before the trouble that holds a long note and is at most
    /// `longLookBack` before the first wrong key; the bar start when there is none.
    private static func lastLongStart(firstWrong: Double, bars: [Double], songNotes: [Note], playerNotes: [Note]) -> Double {
        let fallback = barStart(atOrBefore: firstWrong, bars: bars)
        guard let songMedian = median(of: songNotes.map(\.dur)),
              let playerMedian = median(of: playerNotes.map(\.dur)) else { return fallback }
        let threshold = longFactor * min(songMedian, playerMedian)
        let steps = groupSteps(of: playerNotes)
        let trouble = troubleIndex(in: steps, firstWrong: firstWrong)
        let found = steps.prefix(trouble).last { $0.longest >= threshold && firstWrong - $0.start <= longLookBack }
        return found?.start ?? fallback
    }

    /// The median of the finite values (the mean of the two middle ones for an even count); nil when there are none.
    private static func median(of values: [Double]) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
