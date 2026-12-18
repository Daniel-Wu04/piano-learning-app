import Foundation
import Testing
import PianoCore

/// Where the repo keeps the real songs, found from this file. The folder is not in git, so the
/// tests that need it are skipped when it is missing.
private func songURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PianoCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PianoCore
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("songs/\(name).json")
}

private let realSongNames = ["a-thousand-years", "daylight", "river-flows-in-you"]
private let riverExists = FileManager.default.fileExists(atPath: songURL("river-flows-in-you").path)
private let allRealSongsExist = realSongNames.allSatisfy { FileManager.default.fileExists(atPath: songURL($0).path) }

@Suite("MistakeRewind")
struct MistakeRewindTests {
    // Every time here is a multiple of 1/8, so a gap of exactly 3.0 s is exact in binary arithmetic.
    /// `recordWrong` mutates, which `#expect` cannot do inside its expression.
    private func wrong(_ record: inout MistakeRewind, _ time: Double) -> Bool {
        record.recordWrong(at: time, songTime: 0) != nil
    }

    private func triggers(_ times: [Double]) -> [Bool] {
        var record = MistakeRewind()
        return times.map { record.recordWrong(at: $0, songTime: 0) != nil }
    }

    @Test func constantsAreThreeInThreeSecondsFiveBackThreeCountdown() {
        #expect(MistakeRewind.wrongKeysNeeded == 3)
        #expect(MistakeRewind.window == 3.0)
        #expect(MistakeRewind.rewindSeconds == 5.0)
        #expect(MistakeRewind.countdownSeconds == 3.0)
    }

    @Test func theMethodsHaveTheSavedNames() {
        #expect(RewindMethod.allCases.map(\.rawValue) == ["notes", "bar", "long", "5s"])
        #expect(RewindMethod(rawValue: "long") == .lastLongNote)
        #expect(RewindMethod(rawValue: "nonsense") == nil)
    }

    // MARK: Recording

    @Test func threeWithinTheWindowTriggerOnTheThird() {
        #expect(triggers([10.0, 10.5, 11.0]) == [false, false, true])
    }

    @Test func twoDoNotTrigger() {
        #expect(triggers([10.0, 10.5]) == [false, false])
    }

    @Test func threeSpreadOverMoreThanTheWindowDoNotTrigger() {
        #expect(triggers([10.0, 11.5, 13.125]) == [false, false, false])
    }

    @Test func exactlyTheWindowApartTriggers() {
        #expect(triggers([10.0, 11.5, 13.0]) == [false, false, true])
    }

    @Test func afterATriggerTheNextTwoDoNotTrigger() {
        #expect(triggers([0.0, 0.5, 1.0, 1.5, 2.0]) == [false, false, true, false, false])
    }

    @Test func afterATriggerThreeMoreTriggerAgain() {
        #expect(triggers([0.0, 0.5, 1.0, 1.5, 2.0, 2.5]) == [false, false, true, false, false, true])
    }

    @Test func resetClearsTheRecord() {
        var record = MistakeRewind()
        #expect(!wrong(&record, 0))
        #expect(!wrong(&record, 0.5))
        record.reset()
        #expect(!wrong(&record, 1.0))
        #expect(!wrong(&record, 1.5))
        #expect(wrong(&record, 2.0))
    }

    @Test func slidingWindowTriggersOnTheLastThreeWithinIt() {
        // Wrong at 0, 2, 4, 5: at 4 the one at 0 is too old, at 5 the keys at 2, 4 and 5 are within 3 s.
        #expect(triggers([0.0, 2.0, 4.0, 5.0]) == [false, false, false, true])
    }

    @Test func aNonFiniteTimeIsIgnored() {
        var record = MistakeRewind()
        #expect(!wrong(&record, .nan))
        #expect(!wrong(&record, .infinity))
        #expect(!wrong(&record, -.infinity))
        // None of them counted: two more are still not enough.
        #expect(!wrong(&record, 1.0))
        #expect(!wrong(&record, 1.5))
        #expect(wrong(&record, 2.0))
    }

    @Test func equalRecordsCompareEqual() {
        var a = MistakeRewind()
        var b = MistakeRewind()
        #expect(a == b)
        _ = a.recordWrong(at: 1.0, songTime: 1.0)
        #expect(a != b)
        _ = b.recordWrong(at: 1.0, songTime: 1.0)
        #expect(a == b)
        a.reset()
        b.reset()
        #expect(a == MistakeRewind())
    }

    // MARK: Target

    private let bars = [0.0, 2.0, 4.0, 6.0, 8.0, 10.0, 12.0, 14.0]

    @Test func midSongLandsOnTheBarStartFiveSecondsBackIsIn() {
        // 9.3 - 5 = 4.3, which is in the bar that starts at 4.
        #expect(near(MistakeRewind.target(from: 9.3, bars: bars, notBefore: nil), 4.0))
    }

    @Test func exactlyOnABarAfterSubtractingLandsOnThatBar() {
        #expect(near(MistakeRewind.target(from: 9.0, bars: bars, notBefore: nil), 4.0))
    }

    @Test func justUnderABarLandsOnTheBarBefore() {
        #expect(near(MistakeRewind.target(from: 8.75, bars: bars, notBefore: nil), 2.0))
    }

    @Test func beforeTheFirstBarLandsAtZero() {
        #expect(near(MistakeRewind.target(from: 3.0, bars: bars, notBefore: nil), 0.0))
        #expect(near(MistakeRewind.target(from: 3.0, bars: [1.0, 2.0], notBefore: nil), 0.0))
    }

    @Test func noBarsLandsAtZero() {
        #expect(near(MistakeRewind.target(from: 9.3, bars: [], notBefore: nil), 0.0))
    }

    @Test func theLoopStartIsAFloor() {
        #expect(near(MistakeRewind.target(from: 9.3, bars: bars, notBefore: 6.0), 6.0))
    }

    @Test func aLoopStartBeforeTheLandingChangesNothing() {
        #expect(near(MistakeRewind.target(from: 9.3, bars: bars, notBefore: 2.0), 4.0))
    }

    @Test func theLoopStartAppliesEvenWithNoBars() {
        #expect(near(MistakeRewind.target(from: 9.3, bars: [], notBefore: 6.0), 6.0))
    }

    @Test func unsortedBarsGiveTheSameAnswer() {
        let shuffled = [8.0, 0.0, 14.0, 4.0, 10.0, 2.0, 12.0, 6.0]
        #expect(near(MistakeRewind.target(from: 9.3, bars: shuffled, notBefore: nil), 4.0))
        #expect(near(MistakeRewind.target(from: 9.3, bars: shuffled, notBefore: 6.0), 6.0))
    }

    @Test func nonFiniteBarsAreIgnored() {
        #expect(near(MistakeRewind.target(from: 9.3, bars: [.nan, .infinity, 4.0, -.infinity], notBefore: nil), 4.0))
    }

    // MARK: First wrong key

    @Test func theThirdWrongKeyGivesTheFirstOnesSongTime() {
        var record = MistakeRewind()
        #expect(record.recordWrong(at: 10.0, songTime: 4.0) == nil)
        #expect(record.recordWrong(at: 10.5, songTime: 4.5) == nil)
        #expect(record.recordWrong(at: 11.0, songTime: 5.0) == 4.0)
    }

    @Test func anOlderWrongKeyOutsideTheWindowIsNotTheFirst() {
        // Wrong at 0, 2, 4, 5: at 4 the one at 0 is too old, so the trigger at 5 is for 2, 4 and 5.
        var record = MistakeRewind()
        #expect(record.recordWrong(at: 0.0, songTime: 1.0) == nil)
        #expect(record.recordWrong(at: 2.0, songTime: 2.0) == nil)
        #expect(record.recordWrong(at: 4.0, songTime: 3.0) == nil)
        #expect(record.recordWrong(at: 5.0, songTime: 4.0) == 2.0)
    }

    @Test func theNextRewindStartsItsRecordOverFromTheNewFirstKey() {
        var record = MistakeRewind()
        for (time, songTime) in [(0.0, 1.0), (0.5, 1.5), (1.0, 2.0)] { _ = record.recordWrong(at: time, songTime: songTime) }
        #expect(record.recordWrong(at: 1.5, songTime: 7.0) == nil)
        #expect(record.recordWrong(at: 2.0, songTime: 8.0) == nil)
        #expect(record.recordWrong(at: 2.5, songTime: 9.0) == 7.0)
    }

    @Test func aNonFiniteSongTimeIsIgnored() {
        var record = MistakeRewind()
        #expect(record.recordWrong(at: 1.0, songTime: .nan) == nil)
        #expect(record.recordWrong(at: 1.5, songTime: .infinity) == nil)
        #expect(record.recordWrong(at: 2.0, songTime: 3.0) == nil)
        #expect(record.recordWrong(at: 2.5, songTime: 3.5) == nil)
        #expect(record.recordWrong(at: 3.0, songTime: 4.0) == 3.0)
    }

    // MARK: Landing

    /// Bar lines every 2 s up to 14.
    private let barLines = [0.0, 2.0, 4.0, 6.0, 8.0, 10.0, 12.0, 14.0]

    /// Where `method` lands. The whole song is the player's notes unless `song` says otherwise;
    /// `songTime` is the first wrong key's time unless given.
    private func land(
        _ method: RewindMethod,
        firstWrong: Double,
        songTime: Double? = nil,
        bars: [Double]? = nil,
        player: [Note],
        song: [Note]? = nil,
        notBefore: Double? = nil
    ) -> Double {
        MistakeRewind.landing(
            method,
            firstWrong: firstWrong,
            songTime: songTime ?? firstWrong,
            bars: bars ?? barLines,
            songNotes: song ?? player,
            playerNotes: player,
            notBefore: notBefore
        )
    }

    /// One note every half second from 0.5 to 10.0, each half a second long, except the one at 3.0,
    /// which lasts 2 s.
    private var steady: [Note] {
        (1...20).map { note(60 + $0, 0.5 * Double($0), $0 == 6 ? 2.0 : 0.5) }
    }

    // MARK: Landing: 2 notes back

    @Test func twoNotesBackLandsOnTheStepTwoBeforeTheTroubleStep() {
        // The song waits at 3.5; the steps before it start at 3.0 and 2.5.
        #expect(near(land(.twoNotesBack, firstWrong: 3.5, player: steady), 2.5))
    }

    @Test func twoNotesBackWithFewerThanTwoStepsBeforeLandsOnTheFirstStep() {
        #expect(near(land(.twoNotesBack, firstWrong: 0.5, player: steady), 0.5))
        #expect(near(land(.twoNotesBack, firstWrong: 1.0, player: steady), 0.5))
        #expect(near(land(.twoNotesBack, firstWrong: 1.5, player: steady), 0.5))
        // Exactly two steps before: the first one is the landing too, with nothing to clamp.
        #expect(near(land(.twoNotesBack, firstWrong: 2.0, player: steady), 1.0))
    }

    @Test func twoNotesBackAfterTheLastStepCountsFromTheEnd() {
        // Nothing starts at or after 14.85: the step two before the end starts at 9.5.
        #expect(near(land(.twoNotesBack, firstWrong: 15.0, player: steady), 9.5))
    }

    @Test func twoNotesBackWithNoNotesLandsAtZero() {
        #expect(near(land(.twoNotesBack, firstWrong: 5.0, player: [], song: [note(60, 1.0)]), 0.0))
    }

    @Test func aChordIsOneStep() {
        // 64 starts 0.02 s after 62: one step at 1.5. Counting notes instead of steps would land on 1.52.
        let notes = [note(60, 1.0), note(62, 1.5), note(64, 1.52), note(65, 2.0), note(67, 2.5)]
        #expect(near(land(.twoNotesBack, firstWrong: 2.5, player: notes), 1.5))
    }

    @Test func notesFartherApartThanTheGroupingAreSeparateSteps() {
        let notes = [note(60, 1.0), note(62, 1.5), note(64, 1.54), note(65, 2.0), note(67, 2.5)]
        #expect(near(land(.twoNotesBack, firstWrong: 2.5, player: notes), 1.54))
    }

    @Test func aWrongKeyShortlyAfterAStepStillBelongsToThatStep() {
        // 0.1 s after the step at 3.5: that step is the trouble step, so two before it is 2.5.
        #expect(near(land(.twoNotesBack, firstWrong: 3.6, player: steady), 2.5))
        // 0.2 s after it: the trouble step is the next one, at 4.0.
        #expect(near(land(.twoNotesBack, firstWrong: 3.7, player: steady), 3.0))
    }

    @Test func twoNotesBackIgnoresTheOrderOfTheNotesAndNonFiniteStarts() {
        let shuffled = steady.reversed() + [Note(midi: 60, hand: .right, start: .nan, dur: 0.5)]
        #expect(near(land(.twoNotesBack, firstWrong: 3.5, player: Array(shuffled)), 2.5))
    }

    @Test func twoNotesBackCountsFromTheLaterOfTwoStepsLessThanTheLeadApart() {
        // The steps at 2.0 and 2.1 are 0.1 s apart; the song waits at 2.1. Two steps before it is 1.5
        // (counting from 2.0 would land three back, on 1.0).
        let notes = [note(60, 1.0), note(62, 1.5), note(64, 2.0), note(65, 2.1), note(67, 2.6)]
        #expect(near(land(.twoNotesBack, firstWrong: 2.1, player: notes), 1.5))
        // A wrong key 0.05 s after the 2.1 step still belongs to it.
        #expect(near(land(.twoNotesBack, firstWrong: 2.15, player: notes), 1.5))
    }

    @Test func lastLongNoteSeesALongNoteOnTheStepJustBeforeAQuickOne() {
        // The long note at 2.0 is 0.1 s before the step the song waits on, 2.1: it lies before the
        // trouble, so it is the landing (not the bar start at 1.75).
        let notes = [note(60, 1.0), note(62, 1.5), note(64, 2.0, 2.0), note(65, 2.1), note(67, 2.6), note(69, 3.1)]
        #expect(near(land(.lastLongNote, firstWrong: 2.1, bars: [0.0, 1.75, 3.5], player: notes), 2.0))
    }

    @Test(.enabled(if: riverExists, "songs/river-flows-in-you.json is not present"))
    func riverTwoNotesBackFromAQuickStepLandsTwoStepsBack() throws {
        // REPORT #10: 81 at 56.317, 83 at 56.667 and 81 at 56.767; stuck at 56.767 lands on 56.317, not 55.85.
        let river = try Song.load(from: Data(contentsOf: songURL("river-flows-in-you")))
        let landing = MistakeRewind.landing(.twoNotesBack, firstWrong: 56.767, songTime: 56.767, bars: river.bars,
                                            songNotes: river.notes, playerNotes: river.notes, notBefore: nil)
        #expect(near(landing, 56.317))
    }

    /// The starts of the steps, grouped the way `PracticeSession` and `MistakeRewind` group them.
    private func stepStarts(_ notes: [Note]) -> [Double] {
        var starts: [Double] = []
        for note in notes.sorted(by: { $0.start < $1.start }) {
            if let last = starts.last, note.start - last <= 0.03 + 1e-9 { continue }
            starts.append(note.start)
        }
        return starts
    }

    @Test(.enabled(if: allRealSongsExist, "songs/ is not present"))
    func twoNotesBackOnTheRealSongsAlwaysLandsTwoStepsBeforeTheStepTheSongWaitsOn() throws {
        // Every step of every song and hand choice as the step the song waits on (REPORT #10's sweep).
        for name in realSongNames {
            let song = try Song.load(from: Data(contentsOf: songURL(name)))
            for hands in [HandSelection.both, .left, .right] {
                let player = song.notes.filter {
                    hands == .both || (hands == .left ? $0.hand == .left : $0.hand == .right)
                }
                let steps = stepStarts(player)
                var problems: [String] = []
                for (index, waitingAt) in steps.enumerated() {
                    let landing = MistakeRewind.landing(.twoNotesBack, firstWrong: waitingAt, songTime: waitingAt,
                                                        bars: song.bars, songNotes: song.notes,
                                                        playerNotes: player, notBefore: nil)
                    let expected = steps[max(index - 2, 0)]
                    if landing != expected { problems.append("\(landing) != \(expected) at \(waitingAt)") }
                }
                #expect(problems.isEmpty, "\(name) \(hands): \(problems.count) landings, e.g. \(problems.prefix(3))")
            }
        }
    }

    // MARK: Landing: bar start

    @Test func barStartLandsOnTheBarLineWhenTheWrongKeyIsExactlyOnIt() {
        #expect(near(land(.barStart, firstWrong: 6.0, player: steady), 6.0))
    }

    @Test func barStartBetweenBarLinesLandsOnTheEarlierOne() {
        #expect(near(land(.barStart, firstWrong: 9.3, player: steady), 8.0))
    }

    @Test func barStartBeforeTheFirstBarLandsAtZero() {
        #expect(near(land(.barStart, firstWrong: 0.5, bars: [1.0, 2.0], player: steady), 0.0))
        #expect(near(land(.barStart, firstWrong: 9.3, bars: [], player: steady), 0.0))
    }

    @Test func barStartIgnoresTheOrderOfTheBarsAndNonFiniteOnes() {
        let bars = [8.0, .nan, 0.0, 14.0, 4.0, .infinity, 10.0, 2.0, 12.0, 6.0]
        #expect(near(land(.barStart, firstWrong: 9.3, bars: bars, player: steady), 8.0))
    }

    // MARK: Landing: last long note

    /// A song of half-second notes with one 2 s note at 2.0 and a closing run, for the long-note rule.
    private var withALongNote: [Note] {
        [note(60, 1.0), note(62, 1.5), note(64, 2.0, 2.0), note(65, 4.0), note(67, 4.5), note(69, 5.0)]
    }

    @Test func lastLongNoteLandsOnALongNoteTwoSecondsBack() {
        // The song waits at 4.0; the long note started at 2.0. The bar start would be 4.0.
        #expect(near(land(.lastLongNote, firstWrong: 4.0, player: withALongNote), 2.0))
    }

    @Test func lastLongNoteLandsOnTheStepsStartNotTheLongNotes() {
        // The long note starts 0.02 s after the short one it is pressed with: land on 2.0, not 2.02.
        let notes = [note(60, 1.0), note(62, 1.5), note(63, 2.0), note(64, 2.02, 2.0), note(65, 4.0)]
        #expect(near(land(.lastLongNote, firstWrong: 4.0, player: notes), 2.0))
    }

    @Test func lastLongNoteTakesTheLatestOne() {
        let notes = [note(64, 1.0, 2.0), note(62, 1.5), note(65, 3.0, 1.0), note(60, 4.0), note(67, 5.0)]
        #expect(near(land(.lastLongNote, firstWrong: 5.0, player: notes), 3.0))
    }

    @Test func lastLongNoteMoreThanEightSecondsBackFallsBackToTheBarStart() {
        let notes = [note(64, 2.0, 2.0), note(60, 10.5), note(62, 11.0)]
        // The long note is 11.25 - 2.0 = 9.25 s back. The bar that 11.25 is in starts at 10.0.
        #expect(near(land(.lastLongNote, firstWrong: 11.25, player: notes), 10.0))
    }

    @Test func lastLongNoteExactlyEightSecondsBackStillCounts() {
        let notes = [note(64, 2.0, 2.0), note(60, 4.0), note(62, 6.0), note(65, 10.0)]
        #expect(near(land(.lastLongNote, firstWrong: 10.0, player: notes), 2.0))
    }

    @Test func lastLongNoteWithNoLongNoteFallsBackToTheBarStart() {
        let shortNotes = (1...8).map { note(60 + $0, 0.5 * Double($0)) }
        #expect(near(land(.lastLongNote, firstWrong: 4.0, player: shortNotes), 4.0))
        #expect(near(land(.lastLongNote, firstWrong: 3.5, player: shortNotes), 2.0))
    }

    @Test func aLongNoteAtTheTroubleStepIsNotTheLandingItself() {
        // The player is stuck on the long note at 2.0: nothing long lies before it. The bar starts at 1.75.
        let notes = [note(60, 1.0), note(62, 1.5), note(64, 2.0, 2.0)]
        #expect(near(land(.lastLongNote, firstWrong: 2.0, bars: [0.0, 1.75, 3.5], player: notes), 1.75))
    }

    @Test func longMeansTwiceTheSmallerOfThePlayersAndTheSongsMedianLength() {
        // The player plays the right hand: five notes of 0.5 s and one of 1.25 s, median 0.5.
        // The left hand's six notes of 2 s lift the song's median (the mean of 1.25 and 2) to 1.625.
        // The smaller one, 0.5, makes 1.0 the threshold, so the 1.25 s note is long.
        let left = [0.0, 2.0, 4.0, 6.0, 8.0, 10.0].map { note(48, $0, 2.0, hand: .left) }
        let right = [1.0, 3.0, 5.0, 7.0, 9.0].map { note(60, $0) } + [note(62, 3.5, 1.25)]
        #expect(near(land(.lastLongNote, firstWrong: 9.0, bars: barLines, player: right, song: left + right), 3.5))
    }

    @Test func longMeansTwiceTheSmallerWhenTheSongsMedianIsTheSmallerOne() {
        // The player plays the left hand: notes of 2.5, 1.0, 1.0 and 1.0 s, median 1.0. The right
        // hand's eight notes of 0.5 s pull the song's median down to 0.5. The threshold is 1.0, so the
        // latest long note is the 1.0 s one at 6.0, not the 2.5 s one at 0.0 (the player's median
        // alone would call only that one long).
        let left = [note(48, 0.0, 2.5, hand: .left), note(50, 2.0, 1.0, hand: .left),
                    note(52, 4.0, 1.0, hand: .left), note(53, 6.0, 1.0, hand: .left)]
        let right = (1...8).map { note(72, 0.75 * Double($0) - 0.25, 0.5) }
        #expect(near(land(.lastLongNote, firstWrong: 7.0, bars: barLines, player: left, song: left + right), 6.0))
    }

    @Test func theMedianOfAnEvenCountIsTheMeanOfTheMiddleTwo() {
        // Lengths 0.5, 1.5, 1.0, 0.5: the middle two are 0.5 and 1.0, so the median is 0.75 and a note
        // is long from 1.5 s: the one at 2.0. (The lower middle, 0.5, would make the 1.0 s note at 4.0
        // long too; the upper middle, 1.0, would make nothing long and land on the bar at 6.0.)
        let notes = [note(60, 1.0, 0.5), note(62, 2.0, 1.5), note(64, 4.0, 1.0), note(65, 6.0, 0.5)]
        #expect(near(land(.lastLongNote, firstWrong: 6.0, player: notes), 2.0))
    }

    // MARK: Landing: 5 seconds

    @Test func fiveSecondsIsTheOldRuleFromTheThirdWrongKeysSongTime() {
        // The first wrong key's time does not matter. 9.3 - 5 = 4.3, in the bar that starts at 4.
        #expect(near(land(.fiveSeconds, firstWrong: 9.3, player: steady), 4.0))
        #expect(near(land(.fiveSeconds, firstWrong: 1.0, songTime: 9.3, player: steady), 4.0))
        #expect(near(land(.fiveSeconds, firstWrong: 9.0, player: steady), 4.0))
        #expect(near(land(.fiveSeconds, firstWrong: 8.75, player: steady), 2.0))
        #expect(near(land(.fiveSeconds, firstWrong: 3.0, player: steady), 0.0))
    }

    // MARK: Landing: limits

    @Test func theLoopStartIsAFloorForEveryMethod() {
        // Without a floor at 9.0: 8.0, 8.0, 3.0, 4.0.
        let expected: [RewindMethod: Double] = [.twoNotesBack: 8.0, .barStart: 8.0, .lastLongNote: 3.0, .fiveSeconds: 4.0]
        for method in RewindMethod.allCases {
            #expect(near(land(method, firstWrong: 9.0, player: steady), expected[method] ?? -1), "\(method) without a floor")
        }
        // A floor at 6.0 lifts the two that land earlier.
        let floored6: [RewindMethod: Double] = [.twoNotesBack: 8.0, .barStart: 8.0, .lastLongNote: 6.0, .fiveSeconds: 6.0]
        for method in RewindMethod.allCases {
            #expect(near(land(method, firstWrong: 9.0, player: steady, notBefore: 6.0), floored6[method] ?? -1), "\(method) floor 6")
        }
        // A floor at 8.5 lifts all four.
        for method in RewindMethod.allCases {
            #expect(near(land(method, firstWrong: 9.0, player: steady, notBefore: 8.5), 8.5), "\(method) floor 8.5")
        }
    }

    @Test func aLoopStartThatIsNotFiniteChangesNothing() {
        for method in RewindMethod.allCases {
            let free = land(method, firstWrong: 9.0, player: steady)
            #expect(near(land(method, firstWrong: 9.0, player: steady, notBefore: .nan), free), "\(method)")
        }
    }

    @Test func noMethodLandsLaterThanTheSongTimeOfTheThirdWrongKey() {
        // A floor of 12 would put every landing after the song's own position: it stays at 9.0.
        for method in RewindMethod.allCases {
            #expect(near(land(method, firstWrong: 9.0, player: steady, notBefore: 12.0), 9.0), "\(method) floor 12")
        }
        // The first wrong key reported later than the song time can only land at the song time.
        for method in [RewindMethod.twoNotesBack, .barStart, .lastLongNote] {
            #expect(near(land(method, firstWrong: 9.0, songTime: 2.5, player: steady), 2.5), "\(method) songTime 2.5")
        }
    }
}
