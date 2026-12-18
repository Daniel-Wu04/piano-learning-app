import Testing
import PianoCore

@Suite("Loop, end of song, seek, restart and changing settings")
struct LoopSeekTests {
    private func loopSong() throws -> Song {
        try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 5)])
    }

    /// Plays the three notes inside the loop 1.0...3.5 once, in wait mode.
    private func playLoopOnce(_ session: inout PracticeSession) -> [Event] {
        var events: [Event] = []
        for key in [60, 62, 64] {
            events += session.advance(by: 100)
            #expect(session.isWaiting)
            #expect(session.pendingKeys == [key])
            events += session.keyDown(key)
        }
        return events
    }

    @Test func aLoopRepeatsTwiceAndTheNotesBecomePlayableAgain() throws {
        var session = PracticeSession(
            song: try loopSong(),
            settings: settings(.wait, loop: 1.0...3.5, leadIn: 2.0)
        )
        #expect(session.songTime == -2.0)

        // First pass.
        var events = playLoopOnce(&session)
        #expect(events.filter { if case .hit = $0 { return true } else { return false } }.count == 3)
        #expect(session.loopsCompleted == 0)

        // 3.0 -> 3.5 reaches the end of the loop, wraps to 1.0 - min(2.0, 1.0) = 0.0 and goes on.
        events = session.advance(by: 1.0)
        #expect(events == [.looped])
        #expect(session.loopsCompleted == 1)
        #expect(near(session.songTime, 0.5)) // 0.5 s were left after wrapping to 0.0
        #expect(!session.isWaiting)
        #expect(session.status(ofNote: 0) == .upcoming)

        // Second pass: the same notes are pending again. Each note counts once, by its latest try,
        // so the second round of hits replaces the first instead of adding to it.
        events = playLoopOnce(&session)
        #expect(events.filter { if case .hit = $0 { return true } else { return false } }.count == 3)
        #expect(session.hitCount == 3)
        events = session.advance(by: 1.0)
        #expect(events == [.looped])
        #expect(session.loopsCompleted == 2)

        // The note after the loop is never reached, and the song never ends while looping.
        #expect(!session.isFinished)
        #expect(session.songTime < 3.5)
    }

    @Test func aLoopSwitchesOffSoundingAutoNotesBeforeLooped() throws {
        let song = try makeSong([note(60, 1, 3)])
        var session = PracticeSession(song: song, settings: settings(.listen, loop: 0.5...2.0))
        let events = session.advance(by: 2.5)
        // Starts at 1.0, wraps at 2.0 (note switched off first), restarts from 0.5 and the
        // note starts again at 1.0.
        #expect(events == [
            .autoOn(midi: 60, velocity: 80),
            .autoOff(midi: 60),
            .looped,
            .autoOn(midi: 60, velocity: 80),
        ])
        #expect(near(session.songTime, 1.0))
    }

    @Test func aLoopRestartsAtMostOneSecondBeforeItsStartAndNeverBeforeMinusLeadIn() throws {
        let song = try makeSong([note(60, 10)])
        // lower - min(leadIn, 1) = 5 - 1.
        var a = PracticeSession(song: song, settings: settings(.listen, loop: 5.0...6.0, leadIn: 3.0))
        _ = a.seek(to: 5.5)
        _ = a.advance(by: 0.5)
        #expect(a.loopsCompleted == 1)
        #expect(near(a.songTime, 4.0))
        // lead-in shorter than a second: lower - leadIn.
        var b = PracticeSession(song: song, settings: settings(.listen, loop: 5.0...6.0, leadIn: 0.25))
        _ = b.seek(to: 5.5)
        _ = b.advance(by: 0.5)
        #expect(near(b.songTime, 4.75))
        // Never below -leadIn: -1.5 - 1 would be -2.5, but the lead-in is 2.
        var c = PracticeSession(song: song, settings: settings(.listen, loop: -1.5...1.0, leadIn: 2.0))
        _ = c.advance(by: 3.0)
        #expect(c.loopsCompleted == 1)
        #expect(near(c.songTime, -2.0))
    }

    @Test func aLoopHasToBeLongEnoughToBeUsed() throws {
        // A zero-length loop with no lead-in would wrap forever inside one call; it is ignored.
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen, loop: 0.5...0.5))
        _ = session.advance(by: 100)
        #expect(session.isFinished)
        #expect(session.loopsCompleted == 0)
    }

    @Test func theSongNeverEndsWhileALoopIsSet() throws {
        let song = try makeSong([note(60, 0, 1), note(62, 1, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen, loop: 0.0...1.5))
        var onCount = 0
        for _ in 0..<200 {
            onCount += session.advance(by: 0.1).autoOnKeys.count
        }
        #expect(!session.isFinished)
        #expect(session.loopsCompleted >= 5)
        #expect(onCount > 8)
    }

    @Test func playMissesInsideALoopAreCountedWhenItWraps() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 1.9, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime, loop: 0.5...2.0))
        let events = session.advance(by: 2.0)
        // Neither note was pressed. The second one is only 0.1 s old when the loop wraps at 2.0,
        // but it counts as missed because it is inside the loop.
        #expect(events == [.missed(noteIndex: 0), .missed(noteIndex: 1), .looped])
        #expect(session.missCount == 2)
    }

    @Test func theSongFinishesOnceWhenTheLastNoteEnds() throws {
        let song = try makeSong([note(60, 0, 1), note(62, 1, 1.5)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        _ = session.advance(by: 2.0)
        #expect(!session.isFinished)
        let events = session.advance(by: 100)
        #expect(events == [
            .autoOff(midi: 62),
            .finished(Summary(wrongCount: 0, hitCount: 0, missCount: 0, playerNoteCount: 0, scorePercent: 0)),
        ])
        #expect(session.isFinished)
        #expect(near(session.songTime, 2.5))
        #expect(session.advance(by: 100).isEmpty)
        #expect(session.keyDown(60).isEmpty)
        #expect(session.wrongCount == 0)
    }

    // MARK: seek

    @Test func seekSwitchesOffSoundingNotesAndMarksEarlierNotesPast() throws {
        let song = try makeSong([
            note(48, 0, 5, hand: .left), // auto, long
            note(60, 1), note(62, 2), note(64, 3), note(65, 4),
        ])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(session.advance(by: 5) == [.autoOn(midi: 48, velocity: 80)])
        #expect(session.keyDown(60).count == 1)
        #expect(session.hitCount == 1)

        let events = session.seek(to: 3.0)
        #expect(events == [.autoOff(midi: 48)])
        #expect(near(session.songTime, 3.0))
        // The notes before 3.0 are past: neither pending nor missed. The one at 3.0 is next.
        #expect(session.status(ofNote: 1) == .past)
        #expect(session.status(ofNote: 2) == .past)
        #expect(session.status(ofNote: 3) == .upcoming)
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [64])
        // Counters are kept, and the song carries on from there.
        #expect(session.hitCount == 1)
        #expect(session.keyDown(64) == [.hit(noteIndex: 3)])
        _ = session.advance(by: 5)
        #expect(session.pendingKeys == [65])
        #expect(session.missCount == 0)
    }

    @Test func seekInPlayInTimeDoesNotMissTheSkippedNotes() throws {
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 6)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        _ = session.seek(to: 4.0)
        let events = session.advance(by: 1.0)
        #expect(events.isEmpty)
        #expect(session.missCount == 0)
    }

    @Test func seekPlaysAnAutoNoteThatStartsExactlyAtTheTarget() throws {
        let song = try makeSong([note(60, 1), note(62, 3)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        #expect(session.seek(to: 3.0) == [.autoOn(midi: 62, velocity: 80)])
    }

    @Test func seekingBackAfterTheEndMakesTheSessionPlayableAgain() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        _ = session.advance(by: 100)
        #expect(session.isFinished)
        _ = session.seek(to: 0.0)
        #expect(!session.isFinished)
        let events = session.advance(by: 100)
        #expect(events.autoOnKeys == [60])
        #expect(session.isFinished)
    }

    // MARK: restart

    @Test func restartSwitchesOffNotesZeroesCountersAndReturnsToTheCountIn() throws {
        let song = try makeSong([note(48, 0, 5, hand: .left), note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right, leadIn: 2.0))
        _ = session.advance(by: 100) // count-in, then the auto note, then waits at 1.0
        _ = session.keyDown(60)
        _ = session.keyDown(70) // wrong
        #expect(session.hitCount == 1 && session.wrongCount == 1)
        _ = session.advance(by: 100)
        _ = session.keyDown(62)
        #expect(session.status(ofNote: 1) == .hit)

        let events = session.restart()
        #expect(events == [.autoOff(midi: 48)])
        #expect(session.songTime == -2.0)
        #expect(session.hitCount == 0)
        #expect(session.wrongCount == 0)
        #expect(session.missCount == 0)
        #expect(!session.isFinished)
        #expect(session.status(ofNote: 1) == .upcoming)
        // And it plays again from the start, the auto note included.
        #expect(session.advance(by: 100) == [.autoOn(midi: 48, velocity: 80)])
        #expect(session.pendingKeys == [60])
    }

    @Test func restartZeroesTheLoopCount() throws {
        let song = try makeSong([note(60, 0, 3)])
        var session = PracticeSession(song: song, settings: settings(.listen, loop: 0.0...1.0))
        _ = session.advance(by: 5)
        #expect(session.loopsCompleted >= 2)
        _ = session.restart()
        #expect(session.loopsCompleted == 0)
    }

    @Test func restartAfterTheEndAllowsAFreshRun() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen, leadIn: 1))
        _ = session.advance(by: 100)
        #expect(session.isFinished)
        #expect(session.restart().isEmpty)
        #expect(!session.isFinished)
        #expect(session.songTime == -1.0)
        #expect(session.advance(by: 100).finishedSummaries.count == 1)
    }

    // MARK: apply

    @Test func changingHandsMidSongTurnsTheOtherHandIntoAutoNotes() throws {
        let song = try makeSong([
            note(48, 0, 4, hand: .left),
            note(60, 1), note(62, 2), note(64, 3),
        ])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .both))
        _ = session.advance(by: 100)
        #expect(session.pendingKeys == [48])
        _ = session.keyDown(48)
        _ = session.advance(by: 100)
        _ = session.keyDown(60)
        #expect(session.playerNoteCount == 4)

        // Time 1.0, right after hitting 60. The left hand becomes the app's; hit notes stay hit.
        var right = session.settings
        right.hands = .right
        let events = session.apply(right)
        #expect(events.isEmpty) // nothing was sounding: the player played it
        #expect(session.playerNoteCount == 3)
        _ = session.advance(by: 100)
        #expect(session.pendingKeys == [62])
    }

    @Test func changingModeSwitchesOffSoundingAutoNotes() throws {
        let song = try makeSong([note(48, 0, 4, hand: .left), note(60, 3)])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(session.advance(by: 1) == [.autoOn(midi: 48, velocity: 80)])
        var inTime = session.settings
        inTime.mode = .inTime
        let events = session.apply(inTime)
        #expect(events == [.autoOff(midi: 48)])
        #expect(session.settings.mode == .inTime)
    }

    @Test func changingSpeedOrLoopKeepsEverythingElse() throws {
        let song = try makeSong([note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 100)
        _ = session.keyDown(60)
        var faster = session.settings
        faster.speed = 9
        faster.loop = 0.0...5.0
        #expect(session.apply(faster).isEmpty)
        #expect(session.settings.speed == 1.5)
        #expect(session.settings.loop == 0.0...5.0)
        #expect(session.hitCount == 1)
        #expect(near(session.songTime, 1.0))
        // Half a real second at speed 1.5 is 0.75 song seconds.
        _ = session.advance(by: 0.5)
        #expect(near(session.songTime, 1.75))
    }

    @Test func settingsAreValueTypes() {
        var a = Settings(mode: .inTime, hands: .left, speed: 0.5, loop: 1...2, leadIn: 1)
        let b = a
        a.speed = 1
        #expect(b.speed == 0.5)
        #expect(a != b)
        #expect(Settings() == Settings())
    }

    // MARK: The step to wait for never skips a note still to play

    /// The left hand's 50 starts 17 ms before the right hand's 81 (River's opening chord).
    private func spreadChordSong() throws -> Song {
        try makeSong([note(50, 1.833, 4.6, hand: .left), note(81, 1.85, 0.45), note(76, 2.317, 0.43)])
    }

    @Test func switchingFromOneHandToBothWhileWaitingKeepsWaitingForTheUnplayedKey() throws {
        var session = PracticeSession(song: try spreadChordSong(), settings: settings(.wait, hands: .right))
        _ = session.advance(by: 100)
        #expect(near(session.songTime, 1.85) && session.pendingKeys == [81])

        // The chord's step now starts at 1.833, before now; its 81 is still to play.
        var both = session.settings
        both.hands = .both
        _ = session.apply(both)
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [81])
        #expect(session.advance(by: 100).isEmpty)
        #expect(near(session.songTime, 1.85))
        let press = session.keyDown(81)
        #expect(press == [.hit(noteIndex: 1)])
        _ = session.advance(by: 100)
        #expect(near(session.songTime, 2.317) && session.pendingKeys == [76])
    }

    @Test func switchingFromLeftToBothWhileWaitingKeepsWaitingToo() throws {
        let song = try makeSong([note(81, 1.833), note(50, 1.85, hand: .left), note(52, 2.317, hand: .left)])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .left))
        _ = session.advance(by: 100)
        #expect(near(session.songTime, 1.85) && session.pendingKeys == [50])
        var both = session.settings
        both.hands = .both
        _ = session.apply(both)
        #expect(session.isWaiting && session.pendingKeys == [50])
        let press = session.keyDown(50)
        #expect(press == [.hit(noteIndex: 1)])
    }

    // MARK: Loops: seek, restart, and the notes after the loop

    @Test func aSeekAtOrPastTheLoopsEndGoesToTheLoopsRestartPointWithoutCountingALoop() throws {
        var session = PracticeSession(song: try loopSong(), settings: settings(.wait, loop: 1.0...3.5, leadIn: 2))
        _ = session.seek(to: 1.0)
        for target in [3.5, 4.0, 100] {
            let events = session.seek(to: target, runUp: 0.5) // the run-up is ignored
            #expect(!events.contains(.looped), "seek to \(target)")
            #expect(session.loopsCompleted == 0)
            // The loop's restart point, 1 s before its start, as after a wrap.
            #expect(session.songTime == 0.0, "seek to \(target)")
            #expect(session.status(ofNote: 0) == .upcoming)
        }
        // The landing is the loop's start: a key before it is forgiven.
        let stray = session.keyDown(61)
        #expect(stray.isEmpty && session.wrongCount == 0)
        _ = session.advance(by: 100)
        #expect(session.songTime == 1.0 && session.pendingKeys == [60])
    }

    @Test func aDragPastTheLoopsEndCountsNoLoops() throws {
        // REPORT #9: one seek per frame from 3.0 to 4.5 used to count 11 loops.
        var session = PracticeSession(song: try loopSong(), settings: settings(.wait, loop: 1.0...3.5, leadIn: 2))
        _ = session.seek(to: 1.0)
        var looped = 0
        for step in 0..<16 {
            looped += session.seek(to: 3.0 + Double(step) * 0.1).loopedCount
        }
        #expect(looped == 0)
        #expect(session.loopsCompleted == 0)
    }

    @Test func aSeekInsideTheLoopIsUnchanged() throws {
        var session = PracticeSession(song: try loopSong(), settings: settings(.wait, loop: 1.0...3.5, leadIn: 2))
        let events = session.seek(to: 2.0)
        #expect(events.isEmpty)
        #expect(session.songTime == 2.0)
        #expect(session.status(ofNote: 0) == .past && session.status(ofNote: 1) == .upcoming)
        #expect(session.isWaiting && session.pendingKeys == [62])
        _ = session.seek(to: 2.0, runUp: 0.5)
        #expect(session.songTime == 1.5)
        #expect(session.loopsCompleted == 0)
    }

    @Test func aSeekBeforeTheLoopIsUnchanged() throws {
        // The loop holds 62 and 64; 60 comes before it.
        var session = PracticeSession(song: try loopSong(), settings: settings(.wait, loop: 2.0...3.5, leadIn: 2))
        _ = session.seek(to: 0.5)
        #expect(session.songTime == 0.5)
        #expect(session.status(ofNote: 0) == .upcoming)
        _ = session.advance(by: 100)
        #expect(session.songTime == 1.0 && session.pendingKeys == [60])
        #expect(session.loopsCompleted == 0)
    }

    @Test func restartWithALoopGoesToTheLoopsRestartPoint() throws {
        // The loop holds 62 and 64; 60 comes before it.
        var session = PracticeSession(song: try loopSong(), settings: settings(.wait, loop: 2.0...3.5, leadIn: 2))
        _ = session.advance(by: 100)
        _ = session.keyDown(70) // wrong, while the song waits at 1.0
        for key in [60, 62, 64] {
            _ = session.advance(by: 100)
            _ = session.keyDown(key)
        }
        _ = session.advance(by: 0.6) // wraps at 3.5
        #expect(session.loopsCompleted == 1 && session.hitCount == 3 && session.wrongCount == 1)

        let events = session.restart()
        #expect(!events.contains(.looped))
        #expect(session.songTime == 1.0) // the loop's start less the lead-in, capped at 1 s
        #expect(session.hitCount == 0 && session.missCount == 0 && session.wrongCount == 0)
        #expect(session.loopsCompleted == 0)
        #expect(session.status(ofNote: 0) == .past)
        #expect(session.status(ofNote: 1) == .upcoming)
        // The landing is the loop's start: a key in its lead-in is forgiven.
        let stray = session.keyDown(61)
        #expect(stray.isEmpty && session.wrongCount == 0)
        _ = session.advance(by: 100)
        #expect(session.songTime == 2.0 && session.pendingKeys == [62])
    }

    /// Two notes in the loop 0.99...2.99; 64 at 3.0 is the first note after it (as a bar's first
    /// note sits a few ms after its bar line).
    private func loopEndSong(secondAt second: Double = 2.0) throws -> Song {
        try makeSong([note(60, 1.0), note(62, second), note(64, 3.0)])
    }

    @Test func inWaitForMeTheNoteAfterTheLoopIsNeverJudged() throws {
        var session = PracticeSession(song: try loopEndSong(), settings: settings(.wait, loop: 0.99...2.99, leadIn: 2))
        _ = session.seek(to: 0.99)
        _ = session.advance(by: 1); _ = session.keyDown(60)
        _ = session.advance(by: 1); _ = session.keyDown(62)
        _ = session.advance(by: 0.8) // 2.8, 0.2 s before 64
        let after = session.keyDown(64)
        #expect(after.isEmpty)
        let other = session.keyDown(61)
        #expect(other.isEmpty)
        #expect(session.hitCount == 2 && session.wrongCount == 0)
        #expect(session.status(ofNote: 2) == .upcoming)
        _ = session.advance(by: 0.5)
        #expect(session.loopsCompleted == 1)
        #expect(session.hitCount == 2)
    }

    @Test func inPlayInTimeTheNoteAfterTheLoopIsNotAHit() throws {
        var session = PracticeSession(song: try loopEndSong(), settings: settings(.inTime, loop: 0.99...2.99, leadIn: 2))
        _ = session.seek(to: 0.99)
        _ = session.advance(by: 0.01); _ = session.keyDown(60)
        _ = session.advance(by: 1.0); _ = session.keyDown(62)
        _ = session.advance(by: 0.9) // 2.9, 0.1 s before 64
        let after = session.keyDown(64)
        #expect(after == [.wrong(midi: 64)])
        #expect(session.hitCount == 2)
        #expect(session.status(ofNote: 2) == .upcoming)

        // Without the loop the same press is a hit.
        var free = PracticeSession(song: try loopEndSong(), settings: settings(.inTime, leadIn: 2))
        _ = free.seek(to: 0.99)
        _ = free.advance(by: 1.91)
        let hit = free.keyDown(64)
        #expect(hit == [.hit(noteIndex: 2)])
    }

    @Test func inMyPaceRightAfterTheLoopsLastNoteNoKeyIsJudged() throws {
        var session = PracticeSession(
            song: try loopEndSong(secondAt: 1.5),
            settings: settings(.pace, loop: 0.99...2.99, leadIn: 2)
        )
        _ = session.seek(to: 0.99)
        _ = session.advance(by: 0.2); _ = session.keyDown(60)
        _ = session.advance(by: 0.2); _ = session.keyDown(62) // the loop's last note
        _ = session.advance(by: 0.1) // the player starts the passage again before the wrap
        let first = session.keyDown(60)
        #expect(first.isEmpty)
        let after = session.keyDown(64)
        #expect(after.isEmpty)
        #expect(session.wrongCount == 0 && session.hitCount == 2)
        #expect(session.loopsCompleted == 0)
    }

    @Test func withALoopAKeyAfterTheSongsLastStepIsNeitherHitNorWrong() throws {
        let song = try makeSong([note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(.wait, loop: 0.5...3.0))
        for key in [60, 62] {
            _ = session.advance(by: 100)
            _ = session.keyDown(key)
        }
        let stray = session.keyDown(61)
        #expect(stray.isEmpty)
        #expect(session.wrongCount == 0)
    }
}
