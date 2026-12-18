import Foundation
import Testing
import PianoCore

/// Where the repo keeps the real songs, found from this file so the tests do not depend on the
/// directory they are run from. The folder holds copyrighted data and is not in git, so the tests
/// that need it are skipped when it is missing.
private func songURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PianoCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PianoCore
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("songs/\(name).json")
}

private let riverExists = FileManager.default.fileExists(atPath: songURL("river-flows-in-you").path)
private let thousandYearsExists = FileManager.default.fileExists(atPath: songURL("a-thousand-years").path)

private func realSong(_ name: String) throws -> Song {
    try Song.load(from: Data(contentsOf: songURL(name)))
}

/// River's opening: the left hand's 50 starts 17 ms before the right hand's 81, the way the real
/// song spreads a chord over both hands; then the right hand's 76.
private func spreadChordSong() throws -> Song {
    try makeSong([note(50, 1.833, 4.6, hand: .left), note(81, 1.85, 0.45), note(76, 2.317, 0.43)])
}

@Suite("Run-up, forgiving keys before the landing, and landings inside a chord")
struct RunUpTests {
    // MARK: Rule 1: seek takes a run-up

    @Test func aRunUpPutsTheSongThatFarBeforeTheLanding() throws {
        let song = try makeSong([note(55, 4.5), note(60, 5), note(62, 6)])
        var session = PracticeSession(song: song, settings: settings(.wait, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        #expect(session.songTime == 4)
        #expect(!session.isWaiting)
        // The note in the run-up, before the landing, is not asked for; the one at the landing is.
        #expect(session.status(ofNote: 0) == .past)
        #expect(session.status(ofNote: 1) == .upcoming)
        _ = session.advance(by: 100)
        #expect(session.songTime == 5)
        #expect(session.pendingKeys == [60])
    }

    @Test func aRunUpLongerThanTheWayBackToTheCountInStopsAtMinusLeadIn() throws {
        let song = try makeSong([note(60, 5), note(62, 6)])
        var session = PracticeSession(song: song, settings: settings(.wait, leadIn: 2))
        _ = session.seek(to: 0.5, runUp: 5)
        #expect(session.songTime == -2)
        _ = session.seek(to: 5, runUp: 7.5)
        #expect(session.songTime == -2)
        #expect(session.status(ofNote: 0) == .upcoming)
    }

    @Test(arguments: [Double.nan, -1, .infinity, -.infinity])
    func aRunUpThatIsNegativeOrNotFiniteIsZero(runUp: Double) throws {
        let song = try makeSong([note(60, 5), note(62, 6)])
        var plain = PracticeSession(song: song, settings: settings(.listen, leadIn: 2))
        var odd = plain
        let plainEvents = plain.seek(to: 5)
        let oddEvents = odd.seek(to: 5, runUp: runUp)
        #expect(odd.songTime == 5)
        #expect(oddEvents == plainEvents)
        #expect(oddEvents == [.autoOn(midi: 60, velocity: 80)])
    }

    // MARK: Rule 2: before the landing, keys are forgiving

    @Test(arguments: [PlayMode.wait, .inTime, .pace])
    func inTheRunUpAKeyThatHitsNothingIsForgivenAndJustAfterTheLandingItIsWrong(mode: PlayMode) throws {
        let song = try makeSong([note(60, 5), note(62, 6), note(64, 7)])
        var session = PracticeSession(song: song, settings: settings(mode, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        let inRunUp = session.keyDown(61)
        #expect(inRunUp.isEmpty)
        #expect(session.wrongCount == 0)
        // Past the run-up (Wait for me and My pace stop at the landing's step, Play in time runs on).
        _ = session.advance(by: 1.05)
        #expect(session.songTime >= 5)
        let afterLanding = session.keyDown(61)
        #expect(afterLanding == [.wrong(midi: 61)])
        #expect(session.wrongCount == 1)
    }

    @Test func inWaitForMeTheFirstStepsKeyPressedEarlyInTheRunUpHitsAndTheSongRunsThrough() throws {
        let song = try makeSong([note(60, 5, 0.25), note(62, 6, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.wait, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        _ = session.advance(by: 0.1) // 0.9 s before the step, far outside the usual 0.3 s
        let early = session.keyDown(60)
        #expect(early == [.hit(noteIndex: 0)])
        #expect(session.wrongCount == 0)
        // The song runs through the step at 5 without stopping.
        _ = session.advance(by: 1.0)
        #expect(near(session.songTime, 5.1))
        #expect(!session.isWaiting)
        _ = session.advance(by: 100)
        #expect(session.songTime == 6 && session.pendingKeys == [62])
    }

    @Test func inPlayInTimeAKeyPressedEarlyInTheRunUpIsNotAHitAndTheNoteCanStillBeHitOnTime() throws {
        let song = try makeSong([note(60, 5), note(62, 6)])
        var session = PracticeSession(song: song, settings: settings(.inTime, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        _ = session.advance(by: 0.4) // 0.6 s early
        let early = session.keyDown(60)
        #expect(early.isEmpty)
        #expect(session.hitCount == 0 && session.wrongCount == 0)
        #expect(session.status(ofNote: 0) == .upcoming)
        _ = session.advance(by: 0.6)
        let onTime = session.keyDown(60)
        #expect(onTime == [.hit(noteIndex: 0)])

        // The hit window still works in the run-up: 0.1 s before the landing's note is a hit.
        var close = PracticeSession(song: song, settings: settings(.inTime, leadIn: 2))
        _ = close.seek(to: 5, runUp: 1)
        _ = close.advance(by: 0.9)
        let closeHit = close.keyDown(60)
        #expect(closeHit == [.hit(noteIndex: 0)])
    }

    @Test(arguments: [PlayMode.wait, .inTime, .pace])
    func theCountInBeforeTheFirstNoteIsForgivenTheSameWay(mode: PlayMode) throws {
        let song = try makeSong([note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(mode, leadIn: 2))
        #expect(session.songTime == -2)
        let atStart = session.keyDown(61)
        #expect(atStart.isEmpty)
        #expect(session.wrongCount == 0)
        // Judging starts at 0 (the first note is later): from there a key that hits nothing is wrong.
        _ = session.advance(by: 2.2)
        #expect(session.songTime >= 0)
        let judged = session.keyDown(61)
        #expect(judged == [.wrong(midi: 61)])
        #expect(session.wrongCount == 1)
    }

    @Test func inWaitForMeTheFirstStepsKeyInTheCountInHits() throws {
        let song = try makeSong([note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(.wait, leadIn: 2))
        _ = session.advance(by: 0.5) // song time -1.5, 2.5 s before the first step
        let early = session.keyDown(60)
        #expect(early == [.hit(noteIndex: 0)])
        // From 0 on the usual 0.3 s applies: 0.5 s before the next step is wrong.
        _ = session.advance(by: 3.0)
        #expect(near(session.songTime, 1.5))
        let tooEarly = session.keyDown(62)
        #expect(tooEarly == [.offTime(noteIndex: 1, offset: -0.5)])
    }

    @Test func aSongWhoseFirstNoteStartsBeforeZeroIsJudgedFromThatNote() throws {
        let song = try makeSong([note(60, -0.5), note(62, 1)])
        var session = PracticeSession(song: song, settings: settings(.inTime, leadIn: 2))
        _ = session.advance(by: 1.0) // -1.0
        let before = session.keyDown(61)
        #expect(before.isEmpty)
        _ = session.advance(by: 0.7) // -0.3
        let after = session.keyDown(61)
        #expect(after == [.wrong(midi: 61)])
    }

    @Test func aLoopWrapsLeadInIsForgivenTheSameWayInWaitForMe() throws {
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 5)])
        var session = PracticeSession(song: song, settings: settings(.wait, loop: 1.0...3.5, leadIn: 2))
        _ = session.seek(to: 1.0)
        for key in [60, 62, 64] {
            _ = session.advance(by: 100)
            _ = session.keyDown(key)
        }
        _ = session.advance(by: 0.6) // wraps at 3.5 to 0.0, then 0.1 s on
        #expect(session.loopsCompleted == 1)
        #expect(near(session.songTime, 0.1))
        let stray = session.keyDown(61)
        #expect(stray.isEmpty)
        #expect(session.wrongCount == 0)
        // The loop's first step, 0.9 s ahead, hits; the song then runs through it.
        let early = session.keyDown(60)
        #expect(early == [.hit(noteIndex: 0)])
        _ = session.advance(by: 1.0)
        #expect(near(session.songTime, 1.1))
        #expect(!session.isWaiting)
    }

    @Test func aLoopWrapsLeadInIsForgivenTheSameWayInPlayInTime() throws {
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 5)])
        var session = PracticeSession(song: song, settings: settings(.inTime, loop: 1.0...3.5, leadIn: 2))
        _ = session.seek(to: 1.0)
        _ = session.advance(by: 2.6) // misses the three notes, wraps at 3.5 to 0.0, then 0.1 s on
        #expect(session.loopsCompleted == 1)
        #expect(near(session.songTime, 0.1))
        let stray = session.keyDown(61)
        #expect(stray.isEmpty)
        #expect(session.wrongCount == 0)
        _ = session.advance(by: 1.0) // 1.1: inside the loop
        let judged = session.keyDown(61)
        #expect(judged == [.wrong(midi: 61)])
    }

    // MARK: Rule 3: a landing inside a chord moves to the chord's first note

    @Test func aLandingInsideAChordMovesBackToItsFirstNoteOfEitherHand() throws {
        var session = PracticeSession(song: try spreadChordSong(), settings: settings(.wait))
        _ = session.seek(to: 1.85)
        #expect(near(session.songTime, 1.833))
        #expect(session.status(ofNote: 0) == .upcoming)
        _ = session.advance(by: 100)
        #expect(session.isWaiting && session.pendingKeys == [50, 81])
        let right = session.keyDown(81)
        #expect(right == [.hit(noteIndex: 1)])
        let left = session.keyDown(50)
        #expect(left == [.hit(noteIndex: 0)])
        _ = session.advance(by: 100)
        #expect(near(session.songTime, 2.317) && session.pendingKeys == [76])
    }

    @Test func aNoteUpTo30MillisecondsBeforeTheLandingCountsAndOneFurtherBackDoesNot() throws {
        let within = try makeSong([note(60, 1.0), note(64, 1.03), note(67, 2.0)])
        var a = PracticeSession(song: within, settings: settings(.listen))
        let aEvents = a.seek(to: 1.03)
        #expect(a.songTime == 1.0)
        #expect(aEvents.autoOnKeys == [60])

        let apart = try makeSong([note(60, 1.0), note(64, 1.04), note(67, 2.0)])
        var b = PracticeSession(song: apart, settings: settings(.listen))
        let bEvents = b.seek(to: 1.04)
        #expect(b.songTime == 1.04)
        #expect(b.status(ofNote: 0) == .past)
        #expect(bEvents.autoOnKeys == [64])
    }

    @Test func theLandingLooksBackOnceWithoutChaining() throws {
        // 1.025 is within 30 ms of the landing at 1.05; 1.0 is within 30 ms of 1.025 but not of 1.05.
        let song = try makeSong([note(60, 1.0), note(62, 1.025), note(64, 1.05), note(65, 2.0)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        let events = session.seek(to: 1.05)
        #expect(session.songTime == 1.025)
        #expect(session.status(ofNote: 0) == .past)
        #expect(session.status(ofNote: 1) == .upcoming)
        #expect(events.autoOnKeys == [62])
    }

    @Test(.enabled(if: riverExists, "songs/river-flows-in-you.json is not present"))
    func riverADragThatSnapsToTheSecondNoteOfASpreadChordStillAsksForTheWholeChord() throws {
        // REPORT #4: a drop at 1.87 snaps to the right hand's 81 at 1.85; the left hand's 50 is at 1.833.
        let river = try realSong("river-flows-in-you")
        let landing = ScrubSnap.landing(for: 1.87, bars: river.bars, noteStarts: river.notes.map(\.start))
        #expect(near(landing, 1.85))
        let right81 = try #require(river.notes.firstIndex { $0.midi == 81 && near($0.start, 1.85) })
        var session = PracticeSession(song: river, settings: Settings(mode: .wait, hands: .both))
        _ = session.seek(to: landing)
        #expect(near(session.songTime, 1.833))
        _ = session.advance(by: 10)
        #expect(session.isWaiting && session.pendingKeys == [50, 81])
        let press = session.keyDown(81)
        #expect(press == [.hit(noteIndex: right81)])
        #expect(session.status(ofNote: right81) == .hit)
    }

    // MARK: Rule 6: what a jump may sound

    @Test func withARunUpTheSeekSoundsNothingAndTheNotesSoundAtTheirOwnTimes() throws {
        let song = try makeSong([note(48, 3, hand: .left), note(60, 3), note(62, 3.5)])
        var session = PracticeSession(song: song, settings: settings(.listen, leadIn: 2))
        let jump = session.seek(to: 3, runUp: 1)
        #expect(jump.isEmpty)
        let runUp = session.advance(by: 0.99)
        #expect(runUp.isEmpty)
        let arrival = session.advance(by: 0.02)
        #expect(arrival == [.autoOn(midi: 48, velocity: 80), .autoOn(midi: 60, velocity: 80)])
    }

    @Test func theOtherHandsNoteJustBeforeThePlayersStepSoundsAfterTheRunUpNotAtTheJump() throws {
        var session = PracticeSession(song: try spreadChordSong(), settings: settings(.wait, hands: .right))
        let jump = session.seek(to: 1.85, runUp: 1)
        #expect(jump.autoOnKeys.isEmpty)
        #expect(near(session.songTime, 0.833))
        #expect(session.status(ofNote: 0) == .upcoming)
        let runUp = session.advance(by: 0.99)
        #expect(runUp.isEmpty)
        let arrival = session.advance(by: 0.1)
        #expect(arrival == [.autoOn(midi: 50, velocity: 80)])
        #expect(near(session.songTime, 1.85) && session.isWaiting && session.pendingKeys == [81])
    }

    @Test(.enabled(if: riverExists, "songs/river-flows-in-you.json is not present"))
    func riverARewindToARightHandStepSoundsTheLeftHandsNoteJustBeforeItAfterTheRunUp() throws {
        // REPORT #3: stuck at 2.767 with the right hand, "2 notes back" lands on 81 at 1.85; the left
        // hand's 50 at 1.833 used to be dropped.
        let river = try realSong("river-flows-in-you")
        let player = river.notes.filter { $0.hand == .right }
        let landing = MistakeRewind.landing(.twoNotesBack, firstWrong: 2.767, songTime: 2.767, bars: river.bars,
                                            songNotes: river.notes, playerNotes: player, notBefore: nil)
        #expect(near(landing, 1.85))
        let left50 = try #require(river.notes.firstIndex { $0.midi == 50 && near($0.start, 1.833) })
        var session = PracticeSession(song: river, settings: Settings(mode: .wait, hands: .right))
        _ = session.seek(to: 2.767)
        let jump = session.seek(to: landing, runUp: 1)
        #expect(jump.autoOnKeys.isEmpty)
        #expect(session.status(ofNote: left50) == .upcoming)
        let runUp = session.advance(by: 0.99)
        #expect(runUp.autoOnKeys.isEmpty)
        let arrival = session.advance(by: 0.1)
        #expect(arrival.autoOnKeys == [50])
        #expect(session.isWaiting && session.pendingKeys == [81])
    }

    @Test(.enabled(if: thousandYearsExists, "songs/a-thousand-years.json is not present"))
    func thousandYearsARewindToTheFirstStepSoundsNothingAtTheJump() throws {
        // REPORT #3: right hand stuck at 2.417, "2 notes back" lands on 0, where the left hand's 60 starts.
        let song = try realSong("a-thousand-years")
        let player = song.notes.filter { $0.hand == .right }
        let landing = MistakeRewind.landing(.twoNotesBack, firstWrong: 2.417, songTime: 2.417, bars: song.bars,
                                            songNotes: song.notes, playerNotes: player, notBefore: nil)
        #expect(landing == 0)
        var session = PracticeSession(song: song, settings: Settings(mode: .wait, hands: .right))
        _ = session.seek(to: 2.417)
        let jump = session.seek(to: landing, runUp: 1)
        #expect(jump.autoOnKeys.isEmpty)
        #expect(session.songTime == -1)
        let arrival = session.advance(by: 1.0)
        #expect(arrival.autoOnKeys == [60])
        #expect(session.isWaiting && session.pendingKeys == [67, 76])
    }
}
