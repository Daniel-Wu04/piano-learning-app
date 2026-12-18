import Testing
import PianoCore

/// The ruling (2026-12-17): each note counts once, by the player's most recent try at it, out of
/// the notes played through.
@Suite("Score: each note once, by its latest try")
struct ScoreTests {
    /// Four right-hand notes a second apart.
    private func fourNotes() throws -> Song {
        try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 4)])
    }

    /// Moves `session` to song time `time` and presses `key` there.
    private func press(_ key: Int, at time: Double, in session: inout PracticeSession) -> [Event] {
        var events = session.advance(by: time - session.songTime)
        events += session.keyDown(key)
        return events
    }

    @Test func aRewindAndAReplayCountEachNoteOnceByItsLatestTry() throws {
        var session = PracticeSession(song: try fourNotes(), settings: settings(.inTime))
        _ = press(60, at: 1, in: &session)
        _ = press(62, at: 2, in: &session)
        _ = session.advance(by: 2.5) // 64 and 65 pass unplayed
        #expect(session.hitCount == 2 && session.missCount == 2)
        #expect(session.scorePercent == 50)

        // Sent back before the first note: the results stay until each note is played again.
        _ = session.seek(to: 0.5)
        #expect(session.hitCount == 2 && session.missCount == 2)
        var events: [Event] = []
        events += press(60, at: 1, in: &session)
        events += press(62, at: 2, in: &session)
        // Playing a note again replaces its hit rather than adding a second one.
        #expect(session.hitCount == 2 && session.missCount == 2)
        events += press(64, at: 3, in: &session)
        #expect(session.hitCount == 3 && session.missCount == 1)
        events += press(65, at: 4, in: &session)
        #expect(session.hitCount == 4 && session.missCount == 0)
        #expect(session.scorePercent == 100)
        events += session.advance(by: 10)
        #expect(events.finishedSummaries == [
            Summary(wrongCount: 0, hitCount: 4, missCount: 0, playerNoteCount: 4, scorePercent: 100),
        ])
    }

    @Test func tenLoopPassesThatEachHitHalfTheLoopScoreFiftyPercent() throws {
        // Ten notes (60 at 1, 61 at 2, ...); the loop holds the first two. The player hits only the
        // first on every pass.
        let song = try makeSong((1...10).map { note(59 + $0, Double($0)) })
        var session = PracticeSession(song: song, settings: settings(.inTime, loop: 0.9...2.9))
        _ = session.seek(to: 0.9)
        for _ in 0..<10 {
            _ = press(60, at: 1.0, in: &session)
            _ = session.advance(by: 2.95 - session.songTime) // 61 passes unplayed, then the wrap
        }
        #expect(session.loopsCompleted == 10)
        #expect(session.hitCount == 1 && session.missCount == 1)
        #expect(session.scorePercent == 50)

        // A pass that hits both replaces both results.
        _ = press(60, at: 1.0, in: &session)
        _ = press(61, at: 2.0, in: &session)
        #expect(session.hitCount == 2 && session.missCount == 0)
        #expect(session.scorePercent == 100)

        // And a pass that misses both replaces the hits.
        _ = session.advance(by: 2.95 - session.songTime)
        _ = session.advance(by: 3.0 - session.songTime)
        #expect(session.loopsCompleted == 12)
        #expect(session.hitCount == 0 && session.missCount == 2)
        #expect(session.scorePercent == 0)
    }

    @Test func aSeekForwardAndAPerfectRestScoreFullMarks() throws {
        var session = PracticeSession(song: try fourNotes(), settings: settings(.inTime))
        _ = session.seek(to: 2.5) // the player drags to the second half and plays it perfectly
        var events: [Event] = []
        events += press(64, at: 3, in: &session)
        events += press(65, at: 4, in: &session)
        events += session.advance(by: 10)
        #expect(events.finishedSummaries == [
            Summary(wrongCount: 0, hitCount: 2, missCount: 0, playerNoteCount: 4, scorePercent: 100),
        ])
    }

    @Test func aHandsChangeCountsOnlyTheNotesThePlayerIsResponsibleForNow() throws {
        let song = try makeSong([note(48, 1, hand: .left), note(60, 1.5), note(50, 2, hand: .left), note(62, 2.5)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        var events: [Event] = []
        events += press(48, at: 1, in: &session)
        events += press(60, at: 1.5, in: &session)
        events += press(50, at: 2, in: &session)
        #expect(session.hitCount == 3)

        var right = session.settings
        right.hands = .right
        events += session.apply(right)
        #expect(session.hitCount == 1) // 60 only: the left hand is the app's now
        #expect(session.missCount == 0)

        // Back to both hands: the left hand's hits are still the latest tries at those notes.
        var both = session.settings
        both.hands = .both
        events += session.apply(both)
        #expect(session.hitCount == 3)

        events += session.apply(right)
        events += session.advance(by: 10) // 62 is not pressed
        #expect(events.finishedSummaries == [
            Summary(wrongCount: 0, hitCount: 1, missCount: 1, playerNoteCount: 2, scorePercent: 50),
        ])
    }

    @Test func restartClearsEveryNotesLatestTry() throws {
        var session = PracticeSession(song: try fourNotes(), settings: settings(.inTime))
        _ = press(60, at: 1, in: &session)
        _ = session.advance(by: 1.5) // 62 passes unplayed
        _ = session.keyDown(70)
        #expect(session.hitCount == 1 && session.missCount == 1 && session.wrongCount == 1)

        _ = session.restart()
        #expect(session.hitCount == 0 && session.missCount == 0 && session.wrongCount == 0)
        #expect(session.scorePercent == 0)
        // A hands change counts again from the cleared results: nothing comes back.
        var left = session.settings
        left.hands = .left
        _ = session.apply(left)
        var both = session.settings
        both.hands = .both
        _ = session.apply(both)
        #expect(session.hitCount == 0 && session.missCount == 0)

        // The old miss of 62 is gone: a perfect second half scores full marks.
        _ = session.seek(to: 2.5)
        _ = press(64, at: 3, in: &session)
        _ = press(65, at: 4, in: &session)
        #expect(session.hitCount == 2 && session.missCount == 0)
        #expect(session.scorePercent == 100)
    }

    @Test func inWaitForMePlayingASongAgainAfterASeekBackDoesNotCountItTwice() throws {
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 3)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        for _ in 0..<2 {
            for key in [60, 62, 64] {
                _ = session.advance(by: 100)
                _ = session.keyDown(key)
            }
            #expect(session.hitCount == 3)
            _ = session.seek(to: 0)
        }
        for key in [60, 62, 64] {
            _ = session.advance(by: 100)
            _ = session.keyDown(key)
        }
        let end = session.advance(by: 100)
        #expect(end.finishedSummaries == [
            Summary(wrongCount: 0, hitCount: 3, missCount: 0, playerNoteCount: 3, scorePercent: 100),
        ])
    }

    @Test func theScoreIsZeroBeforeAnyNoteWasPlayedThrough() throws {
        var session = PracticeSession(song: try fourNotes(), settings: settings(.inTime))
        #expect(session.scorePercent == 0)
        _ = session.advance(by: 0.5)
        #expect(session.scorePercent == 0)
    }
}
