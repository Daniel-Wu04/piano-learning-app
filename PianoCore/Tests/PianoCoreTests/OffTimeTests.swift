import Testing
import PianoCore

/// The note and offset of `events` when they are exactly one `.offTime` event.
private func offTime(_ events: [Event]) -> (noteIndex: Int, offset: Double)? {
    guard events.count == 1, case let .offTime(noteIndex, offset) = events[0] else { return nil }
    return (noteIndex, offset)
}

/// A fresh Play in time session of `song`, `time` seconds in, then key 60 pressed.
private func press60(_ song: Song, at time: Double) -> (events: [Event], session: PracticeSession) {
    var session = PracticeSession(song: song, settings: settings(.inTime))
    _ = session.advance(by: time)
    let events = session.keyDown(60)
    return (events, session)
}

@Suite("A right key at the wrong time is early or late, not wrong")
struct OffTimeTests {
    /// Key 60 at 1.0 s for 0.25 s, and a note far away so the song does not end.
    private func oneNote(dur: Double = 0.25) throws -> Song {
        try makeSong([note(60, 1, dur), note(72, 10)])
    }

    // MARK: Play in time: late

    @Test func aRightKey02SecondsLateIsLateNotWrong() throws {
        let (events, session) = press60(try oneNote(), at: 1.2)
        let late = try #require(offTime(events))
        #expect(late.noteIndex == 0)
        #expect(near(late.offset, 0.2))
        #expect(session.lateCount == 1 && session.earlyCount == 0)
        // Nothing else changes: the note stays missed, and the score with it.
        #expect(session.wrongCount == 0 && session.hitCount == 0 && session.missCount == 1)
        #expect(session.status(ofNote: 0) == .missed)
        #expect(session.scorePercent == 0)
    }

    @Test func aRightKey07SecondsLateOnAShortNoteIsWrong() throws {
        let (events, session) = press60(try oneNote(), at: 1.7)
        #expect(events == [.wrong(midi: 60)])
        #expect(session.wrongCount == 1 && session.lateCount == 0)
    }

    @Test func aRightKey07SecondsLateOnANoteStillSoundingIsLate() throws {
        // One second long: at 1.7 it still sounds.
        var (events, session) = press60(try oneNote(dur: 1.0), at: 1.7)
        let late = try #require(offTime(events))
        #expect(late.noteIndex == 0)
        #expect(near(late.offset, 0.7))
        #expect(session.lateCount == 1 && session.wrongCount == 0)
        // Once it has ended (2.0), the same key is wrong.
        _ = session.advance(by: 0.35)
        events = session.keyDown(60)
        #expect(events == [.wrong(midi: 60)])
        #expect(session.lateCount == 1 && session.wrongCount == 1)
    }

    // MARK: Play in time: early

    @Test func aRightKey03SecondsEarlyIsEarlyAndTheNoteCanStillBeHit() throws {
        var (events, session) = press60(try oneNote(), at: 0.7)
        let early = try #require(offTime(events))
        #expect(early.noteIndex == 0)
        #expect(near(early.offset, -0.3))
        #expect(session.earlyCount == 1 && session.lateCount == 0 && session.wrongCount == 0)
        #expect(session.status(ofNote: 0) == .upcoming)
        // The same key again in time hits the note.
        _ = session.advance(by: 0.25) // 0.95: 0.05 s early
        events = session.keyDown(60)
        #expect(events == [.hit(noteIndex: 0)])
        #expect(session.hitCount == 1 && session.earlyCount == 1 && session.wrongCount == 0)
        #expect(session.scorePercent == 100)
    }

    @Test func aRightKey07SecondsEarlyIsWrong() throws {
        let (events, session) = press60(try oneNote(), at: 0.3)
        #expect(events == [.wrong(midi: 60)])
        #expect(session.wrongCount == 1 && session.earlyCount == 0)
        #expect(session.status(ofNote: 0) == .upcoming)
    }

    // MARK: Play in time: the edges

    @Test func theEdgesAreAHitUpTo015AndEarlyOrLateUpTo06() throws {
        // Key 60 at 2.0 s for 0.25 s: it has stopped sounding well before 0.6 s late.
        let song = try makeSong([note(60, 2, 0.25), note(72, 10)])
        #expect(press60(song, at: 1.39).events == [.wrong(midi: 60)]) // 0.61 early
        let sixEarly = try #require(offTime(press60(song, at: 1.4).events))
        #expect(near(sixEarly.offset, -0.6))
        let justEarly = try #require(offTime(press60(song, at: 1.84).events))
        #expect(near(justEarly.offset, -0.16))
        #expect(press60(song, at: 1.85).events == [.hit(noteIndex: 0)]) // 0.15 early
        #expect(press60(song, at: 2.15).events == [.hit(noteIndex: 0)]) // 0.15 late
        let justLate = try #require(offTime(press60(song, at: 2.16).events))
        #expect(near(justLate.offset, 0.16))
        let sixLate = try #require(offTime(press60(song, at: 2.6).events))
        #expect(near(sixLate.offset, 0.6))
        #expect(press60(song, at: 2.61).events == [.wrong(midi: 60)]) // 0.61 late
    }

    // MARK: Play in time: what is never early or late

    @Test func aKeyInNoNoteIsWrong() throws {
        var session = PracticeSession(song: try oneNote(), settings: settings(.inTime))
        _ = session.advance(by: 1.2)
        let events = session.keyDown(61)
        #expect(events == [.wrong(midi: 61)])
        #expect(session.wrongCount == 1 && session.earlyCount == 0 && session.lateCount == 0)
    }

    @Test func aNoteAlreadyHitPressedAgainIsWrong() throws {
        var session = PracticeSession(song: try oneNote(), settings: settings(.inTime))
        _ = session.advance(by: 1.0)
        let hit = session.keyDown(60)
        #expect(hit == [.hit(noteIndex: 0)])
        _ = session.advance(by: 0.3) // 0.3 s after the note's start
        let again = session.keyDown(60)
        #expect(again == [.wrong(midi: 60)])
        #expect(session.lateCount == 0 && session.wrongCount == 1)
    }

    @Test func aNoteBeforeTheLandingIsPastAndNeverLate() throws {
        let song = try makeSong([note(60, 2.8, 0.5), note(72, 10)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        _ = session.seek(to: 3.0)
        #expect(session.status(ofNote: 0) == .past)
        // 0.2 s after its start and still sounding, but past.
        let events = session.keyDown(60)
        #expect(events == [.wrong(midi: 60)])
        #expect(session.lateCount == 0)
    }

    @Test func theOtherHandsNoteIsNeverEarlyOrLate() throws {
        let song = try makeSong([note(48, 1, 0.25, hand: .left), note(72, 10)])
        var session = PracticeSession(song: song, settings: settings(.inTime, hands: .right))
        _ = session.advance(by: 1.3)
        let events = session.keyDown(48)
        #expect(events == [.wrong(midi: 48)])
        #expect(session.lateCount == 0)
    }

    // MARK: Play in time: which note

    @Test func ofTwoNotesOfTheKeyTheNearerWinsAndATieGoesToTheLateOne() throws {
        let song = try makeSong([note(60, 1, 0.25), note(60, 2, 0.25), note(72, 10)])
        // 1.4: 0.4 s after the first, 0.6 s before the second.
        let a = try #require(offTime(press60(song, at: 1.4).events))
        #expect(a.noteIndex == 0 && near(a.offset, 0.4))
        // 1.6: 0.6 s after the first, 0.4 s before the second.
        let b = try #require(offTime(press60(song, at: 1.6).events))
        #expect(b.noteIndex == 1 && near(b.offset, -0.4))
        // 1.5: as far from both.
        let (events, session) = press60(song, at: 1.5)
        let c = try #require(offTime(events))
        #expect(c.noteIndex == 0 && near(c.offset, 0.5))
        #expect(session.lateCount == 1 && session.earlyCount == 0)
    }

    @Test func aNoteAtOrAfterTheLoopsEndIsNeverEarly() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 2.1, 0.25), note(72, 10)])
        var looped = PracticeSession(song: song, settings: settings(.inTime, loop: 0.5...2.0))
        _ = looped.advance(by: 1.7) // 0.4 s before 62, which starts after the loop's end
        let inLoop = looped.keyDown(62)
        #expect(inLoop == [.wrong(midi: 62)])
        #expect(looped.earlyCount == 0)

        var free = PracticeSession(song: song, settings: settings(.inTime))
        _ = free.advance(by: 1.7)
        let early = try #require(offTime(free.keyDown(62)))
        #expect(early.noteIndex == 1 && near(early.offset, -0.4))
    }

    @Test func beforeTheLandingAKeyIsForgivenNotEarly() throws {
        let song = try makeSong([note(60, 5, 0.25), note(62, 6, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        _ = session.advance(by: 0.6) // 4.6: 0.4 s before the landing's note
        let forgiven = session.keyDown(60)
        #expect(forgiven.isEmpty)
        #expect(session.earlyCount == 0 && session.wrongCount == 0)
        #expect(session.status(ofNote: 0) == .upcoming)
        // After the landing the same distance is early.
        _ = session.advance(by: 0.9) // 5.5: 0.5 s before 62
        let early = try #require(offTime(session.keyDown(62)))
        #expect(early.noteIndex == 1 && near(early.offset, -0.5))
    }

    // MARK: Wait for me and My pace

    @Test func inWaitForMeAKeyOfTheStepPressedTooEarlyIsEarlyFromTheStepsStart() throws {
        // A step at 1.0 holding 60 and 64 (64 starts 20 ms later), then 67 at 3.0.
        let song = try makeSong([note(60, 1), note(64, 1.02), note(67, 3)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 0.5) // 0.5 s before the step
        let early = session.keyDown(64)
        #expect(early == [.offTime(noteIndex: 1, offset: -0.5)])
        #expect(session.earlyCount == 1 && session.wrongCount == 0 && session.hitCount == 0)
        #expect(session.status(ofNote: 1) == .upcoming)
        // Within 0.3 s of the step it hits as before.
        _ = session.advance(by: 0.25)
        let hit = session.keyDown(64)
        #expect(hit == [.hit(noteIndex: 1)])
        // A key of a later step is still wrong.
        let later = session.keyDown(67)
        #expect(later == [.wrong(midi: 67)])
        #expect(session.earlyCount == 1 && session.wrongCount == 1 && session.lateCount == 0)
    }

    @Test func inWaitForMeTheForgivenRunUpStillHits() throws {
        let song = try makeSong([note(60, 5, 0.25), note(62, 6, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.wait, leadIn: 2))
        _ = session.seek(to: 5, runUp: 1)
        _ = session.advance(by: 0.1) // 0.9 s before the step, in the run-up
        let early = session.keyDown(60)
        #expect(early == [.hit(noteIndex: 0)])
        #expect(session.earlyCount == 0)
    }

    @Test func myPaceIsUnchangedAnyDistanceHits() throws {
        let song = try makeSong([note(60, 0), note(62, 3), note(64, 6)])
        var session = PracticeSession(song: song, settings: settings(.pace))
        let first = session.keyDown(60)
        #expect(first == [.hit(noteIndex: 0)])
        _ = session.advance(by: 0.075) // half the slide: 1.5 s short of the step at 3
        let ahead = session.keyDown(62)
        #expect(ahead == [.hit(noteIndex: 1)])
        #expect(session.earlyCount == 0 && session.lateCount == 0 && session.wrongCount == 0)
    }

    // MARK: Counters

    @Test func countersAreKeptAcrossASeekClearedByRestartAndInTheSummary() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 2, 0.25), note(64, 3, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        _ = session.advance(by: 1.3)
        let late = session.keyDown(60) // 0.3 s late
        #expect(offTime(late)?.noteIndex == 0)
        _ = session.advance(by: 0.3)
        let early = session.keyDown(62) // 0.4 s early
        #expect(offTime(early)?.noteIndex == 1)
        _ = session.advance(by: 0.4)
        let hit = session.keyDown(62)
        #expect(hit == [.hit(noteIndex: 1)])
        #expect(session.earlyCount == 1 && session.lateCount == 1)

        // A seek keeps them.
        var seeked = session
        _ = seeked.seek(to: 0.5)
        #expect(seeked.earlyCount == 1 && seeked.lateCount == 1)

        // The song's end reports them.
        let end = session.advance(by: 100)
        let summary = try #require(end.finishedSummaries.first)
        #expect(summary.earlyCount == 1 && summary.lateCount == 1)
        #expect(summary.wrongCount == 0 && summary.hitCount == 1 && summary.missCount == 2)

        // Restart clears them.
        _ = session.restart()
        #expect(session.earlyCount == 0 && session.lateCount == 0)

        // A summary made without them has none.
        let plain = Summary(wrongCount: 1, hitCount: 2, missCount: 3, playerNoteCount: 5, scorePercent: 40)
        #expect(plain.earlyCount == 0 && plain.lateCount == 0)
    }

    @Test func listenJudgesNoKey() throws {
        var session = PracticeSession(song: try oneNote(), settings: settings(.listen))
        _ = session.advance(by: 1.3)
        let events = session.keyDown(60)
        #expect(events.isEmpty)
        #expect(session.lateCount == 0)
    }
}
