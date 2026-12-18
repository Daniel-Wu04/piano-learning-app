import Testing
import PianoCore

/// One frame of a 60 Hz screen, in real seconds.
private let frame = 1.0 / 60

/// Advances `session` by `count` frames and returns every event they gave.
private func frames(_ count: Int, of session: inout PracticeSession) -> [Event] {
    var events: [Event] = []
    for _ in 0..<count {
        events += session.advance(by: frame)
    }
    return events
}

@Suite("My pace mode")
struct PaceModeTests {
    // MARK: Sliding to the next step

    @Test(arguments: [0.25, 1.0, 1.5])
    func aSlideOverA3SecondGapTakes150MillisecondsAtAnySpeed(speed: Double) throws {
        let song = try makeSong([note(60, 0), note(62, 3)])
        func pressedFirstStep() -> PracticeSession {
            var session = PracticeSession(song: song, settings: settings(.pace, speed: speed))
            #expect(session.isWaiting && session.pendingKeys == [60])
            let hit = session.keyDown(60)
            #expect(hit == [.hit(noteIndex: 0)])
            return session
        }

        // 3 song seconds in 0.15 s is 20 song seconds per real second: 0.14 s reach 2.8.
        var short = pressedFirstStep()
        let shortEvents = short.advance(by: 0.14)
        #expect(shortEvents.isEmpty)
        #expect(near(short.songTime, 2.8))
        #expect(!short.isWaiting)
        _ = short.advance(by: 0.01)
        #expect(short.songTime == 3.0)
        #expect(short.isWaiting && short.pendingKeys == [62])

        // In frames of 1/60 s: 8 frames are short of the step, the 9th (0.15 s in all) lands on it.
        var framed = pressedFirstStep()
        _ = frames(8, of: &framed)
        #expect(near(framed.songTime, 8 * frame * 20))
        #expect(!framed.isWaiting)
        _ = frames(1, of: &framed)
        #expect(framed.songTime == 3.0)
        #expect(framed.isWaiting && framed.pendingKeys == [62])

        // In one call of 0.15 s.
        var once = pressedFirstStep()
        _ = once.advance(by: 0.15)
        #expect(once.songTime == 3.0)
        #expect(once.isWaiting && once.pendingKeys == [62])
    }

    @Test func theCountInIsOneSlideOf150Milliseconds() throws {
        let song = try makeSong([note(60, 0), note(62, 1)])
        var session = PracticeSession(song: song, settings: settings(.pace, leadIn: 2))
        #expect(session.songTime == -2.0)
        // 2 song seconds in 0.15 s: after 0.14 s the song is 0.1333 s short of 0.
        _ = session.advance(by: 0.14)
        #expect(near(session.songTime, -2 + 0.14 * 2 / 0.15))
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.01)
        #expect(session.songTime == 0.0)
        #expect(session.isWaiting && session.pendingKeys == [60])
    }

    @Test func theSongWaitsAtAStepHoweverLongTimeRuns() throws {
        let song = try makeSong([note(60, 1), note(62, 2)])
        var session = PracticeSession(song: song, settings: settings(.pace))
        _ = session.advance(by: 0.15)
        #expect(session.songTime == 1.0 && session.isWaiting)
        for seconds in [frame, 0.5, 10, 1000, 1_000_000] {
            let events = session.advance(by: seconds)
            #expect(events.isEmpty)
            #expect(session.songTime == 1.0)
            #expect(session.isWaiting && session.pendingKeys == [60])
        }
        let manyFrames = frames(600, of: &session)
        #expect(manyFrames.isEmpty)
        #expect(session.songTime == 1.0 && session.isWaiting)

        let hit = session.keyDown(60)
        #expect(hit == [.hit(noteIndex: 0)])
        _ = session.advance(by: 0.15)
        #expect(session.songTime == 2.0 && session.pendingKeys == [62])
    }

    @Test func aStepOfTwoKeysNeedsBothAndTheSecondPressLetsTheSongGo() throws {
        let song = try makeSong([note(60, 1), note(64, 1), note(67, 2)])
        var session = PracticeSession(song: song, settings: settings(.pace))
        _ = session.advance(by: 0.15)
        #expect(session.songTime == 1.0 && session.pendingKeys == [60, 64])

        let first = session.keyDown(60)
        #expect(first == [.hit(noteIndex: 0)])
        #expect(session.isWaiting && session.pendingKeys == [64])
        let stillWaiting = session.advance(by: 5)
        #expect(stillWaiting.isEmpty)
        #expect(session.songTime == 1.0)

        let second = session.keyDown(64)
        #expect(second == [.hit(noteIndex: 1)])
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.15)
        #expect(session.songTime == 2.0 && session.pendingKeys == [67])
        #expect(session.hitCount == 2 && session.wrongCount == 0)
    }

    @Test func aKeyOfTheNextStepPressedMidSlideHitsAndAKeyOfNoStepIsWrong() throws {
        let song = try makeSong([note(60, 0), note(62, 3), note(64, 6)])
        var session = PracticeSession(song: song, settings: settings(.pace))
        _ = session.keyDown(60)
        _ = session.advance(by: 0.075) // half the slide: 1.5 s short of the step at 3
        #expect(near(session.songTime, 1.5))

        let ahead = session.keyDown(62)
        #expect(ahead == [.hit(noteIndex: 1)])
        let stray = session.keyDown(61)
        #expect(stray == [.wrong(midi: 61)])
        #expect(session.hitCount == 2)
        #expect(session.wrongCount == 1)

        // The step at 3 is done, so the song slides on from 1.5 to 6: 4.5 song seconds in 0.15 s.
        _ = session.advance(by: 0.14)
        #expect(near(session.songTime, 1.5 + 0.14 * 4.5 / 0.15))
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.01)
        #expect(session.songTime == 6.0 && session.pendingKeys == [64])

        // Wait for me at the same place: 1.5 s ahead is past its 0.3 s window, so wrong.
        var wait = PracticeSession(song: song, settings: settings(.wait))
        _ = wait.keyDown(60)
        _ = wait.advance(by: 1.5)
        let tooEarly = wait.keyDown(62)
        #expect(tooEarly == [.offTime(noteIndex: 1, offset: -1.5)])
    }

    // MARK: The other hand

    /// The player's right hand at 0 and 3 s; three left-hand notes of 0.25 s in between.
    private func oneHandSong() throws -> Song {
        try makeSong([
            note(72, 0), note(74, 3),
            note(48, 0.5, 0.25, hand: .left),
            note(52, 1.0, 0.25, hand: .left),
            note(55, 1.5, 0.25, hand: .left),
        ])
    }

    @Test func theOtherHandSoundsAsTheSlidePassesEachForAtLeast300Milliseconds() throws {
        var session = PracticeSession(song: try oneHandSong(), settings: settings(.pace, hands: .right))
        _ = session.keyDown(72)
        // The slide passes 0.5, 1.0 and 1.5 at 0.025, 0.05 and 0.075 s and stops at 3.0 at 0.15 s.
        let slide = session.advance(by: 0.15)
        #expect(slide == [
            .autoOn(midi: 48, velocity: 80),
            .autoOn(midi: 52, velocity: 80),
            .autoOn(midi: 55, velocity: 80),
        ])
        #expect(session.songTime == 3.0 && session.isWaiting)

        // Their song ends (0.75, 1.25, 1.75) are long passed, but at 0.32 s none has sounded 0.3 s.
        let early = session.advance(by: 0.17)
        #expect(early.isEmpty)
        // 48 has had its 0.3 s at 0.325 s, 52 at 0.35 s and 55 at 0.375 s.
        let first = session.advance(by: 0.01)
        #expect(first == [.autoOff(midi: 48)])
        let rest = session.advance(by: 0.1)
        #expect(rest == [.autoOff(midi: 52), .autoOff(midi: 55)])
        let after = session.advance(by: 10)
        #expect(after.isEmpty)
        #expect(session.songTime == 3.0 && session.pendingKeys == [74])
    }

    @Test func inFramesEachOtherHandNoteGoesOffInTheFrameItsTimeIsUp() throws {
        var session = PracticeSession(song: try oneHandSong(), settings: settings(.pace, hands: .right))
        _ = session.keyDown(72)
        // Real time at which each note starts during the slide.
        let startsAt: [Int: Double] = [48: 0.025, 52: 0.05, 55: 0.075]
        var ons: [Int] = []
        var offAt: [Int: Double] = [:]
        var clock = 0.0
        for _ in 0..<30 { // 0.5 s
            let events = session.advance(by: frame)
            clock += frame
            for event in events {
                switch event {
                case let .autoOn(midi, _):
                    ons.append(midi)
                    #expect(clock <= 0.15 + 1e-9, "\(midi) should start during the slide")
                case let .autoOff(midi):
                    offAt[midi] = clock
                default:
                    Issue.record("unexpected event \(event)")
                }
            }
        }
        #expect(ons == [48, 52, 55])
        #expect(Set(offAt.keys) == [48, 52, 55])
        for (midi, start) in startsAt {
            let off = offAt[midi] ?? -1
            #expect(off >= start + 0.3 - 1e-9, "\(midi) went off at \(off) s, before its 0.3 s")
            #expect(off < start + 0.3 + frame + 1e-9, "\(midi) went off at \(off) s, a frame late")
        }
        #expect(session.songTime == 3.0 && session.isWaiting)
    }

    @Test func anOtherHandNoteLongerThanTheGapSoundsWhileTheSongWaits() throws {
        let song = try makeSong([
            note(72, 0), note(74, 3), note(76, 6),
            note(48, 0.5, 4, hand: .left), // sounds from 0.5 to 4.5
        ])
        var session = PracticeSession(song: song, settings: settings(.pace, hands: .right))
        _ = session.keyDown(72)
        let slide = session.advance(by: 0.15)
        #expect(slide == [.autoOn(midi: 48, velocity: 80)])
        #expect(session.songTime == 3.0 && session.isWaiting)
        for seconds in [0.3, 1, 100] {
            let waiting = session.advance(by: seconds)
            #expect(waiting.isEmpty)
        }

        _ = session.keyDown(74)
        // 3 -> 6 at 20 song seconds per second: the song passes 4.5 after 0.075 s.
        let before = session.advance(by: 0.07)
        #expect(before.isEmpty)
        let passed = session.advance(by: 0.01)
        #expect(passed == [.autoOff(midi: 48)])
        _ = session.advance(by: 0.07)
        #expect(session.songTime == 6.0 && session.pendingKeys == [76])
    }

    @Test func theSameKeyTwiceInOneSlideGoesOffThenOnAgain() throws {
        let song = try makeSong([
            note(72, 0), note(74, 3),
            note(48, 0.5, 0.25, hand: .left),
            note(48, 1.0, 0.25, hand: .left),
        ])
        var session = PracticeSession(song: song, settings: settings(.pace, hands: .right))
        _ = session.keyDown(72)
        // The first 48 has sounded 0.025 s when the second starts at 0.05 s.
        let slide = session.advance(by: 0.15)
        #expect(slide == [
            .autoOn(midi: 48, velocity: 80),
            .autoOff(midi: 48),
            .autoOn(midi: 48, velocity: 80),
        ])
        // The second one counts its 0.3 s from 0.05 s: still on at 0.33 s, off by 0.36 s.
        let early = session.advance(by: 0.18)
        #expect(early.isEmpty)
        let late = session.advance(by: 0.03)
        #expect(late == [.autoOff(midi: 48)])
    }

    // MARK: The end

    /// Right hand at 0, 1 and 2 s (the song ends at 2.5); a short left-hand note at 2.2 s, inside
    /// the last slide.
    private func endSong() throws -> Song {
        try makeSong([
            note(60, 0), note(62, 1), note(64, 2),
            note(50, 2.2, 0.1, hand: .left),
        ])
    }

    /// Plays `endSong` in `mode` with the right hand: one wrong key at the first step, then every key.
    private func playEndSong(_ mode: PlayMode) throws -> (events: [Event], session: PracticeSession) {
        var session = PracticeSession(song: try endSong(), settings: settings(mode, hands: .right))
        var events = session.advance(by: 10)
        events += session.keyDown(61)
        for key in [60, 62, 64] {
            events += session.advance(by: 10)
            #expect(session.pendingKeys == [key])
            events += session.keyDown(key)
        }
        events += session.advance(by: 10)
        return (events, session)
    }

    @Test func theEndGivesTheSameSummaryAsWaitForMeOnce() throws {
        let pace = try playEndSong(.pace)
        let wait = try playEndSong(.wait)
        #expect(pace.session.isFinished && wait.session.isFinished)
        #expect(pace.events.finishedSummaries == [
            Summary(wrongCount: 1, hitCount: 3, missCount: 0, playerNoteCount: 3, scorePercent: 100),
        ])
        #expect(pace.events.finishedSummaries == wait.events.finishedSummaries)
        #expect(pace.events.autoOnKeys == [50] && pace.events.autoOffKeys == [50])
        var finished = pace.session
        let afterEnd = finished.advance(by: 10)
        #expect(afterEnd.isEmpty)
    }

    @Test func theSongFinishesOnlyAfterANoteOfTheLastSlideHadItsTime() throws {
        var session = PracticeSession(song: try endSong(), settings: settings(.pace, hands: .right))
        for key in [60, 62] {
            _ = session.keyDown(key)
            _ = session.advance(by: 0.15)
        }
        #expect(session.songTime == 2.0 && session.pendingKeys == [64])
        _ = session.keyDown(64)

        // 2.0 -> 2.5 (the song's end) in 0.15 s; the song passes 2.2 after 0.06 s.
        let slide = session.advance(by: 0.15)
        #expect(slide == [.autoOn(midi: 50, velocity: 80)])
        #expect(session.songTime == 2.5)
        #expect(!session.isFinished)
        // The note has its 0.3 s at 0.36 s.
        let held = session.advance(by: 0.2)
        #expect(held.isEmpty)
        #expect(!session.isFinished)
        let end = session.advance(by: 0.02)
        #expect(end == [
            .autoOff(midi: 50),
            .finished(Summary(wrongCount: 0, hitCount: 3, missCount: 0, playerNoteCount: 3, scorePercent: 100)),
        ])
        #expect(session.isFinished)
        let afterEnd = session.advance(by: 1)
        #expect(afterEnd.isEmpty)
    }

    // MARK: Loop, seek, changing mode

    @Test func aLoopWrapsAfterItsLastStepAndSlidesToItsFirstStep() throws {
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 5)])
        var session = PracticeSession(song: song, settings: settings(.pace, loop: 1.0...3.5, leadIn: 2))
        for key in [60, 62, 64] {
            _ = session.advance(by: 0.15)
            #expect(session.isWaiting && session.pendingKeys == [key])
            _ = session.keyDown(key)
        }
        // The step at 5 lies past the loop, so the slide heads for the loop's end: 3.0 -> 3.5 in 0.15 s.
        let before = session.advance(by: 0.14)
        #expect(before.isEmpty)
        #expect(session.songTime < 3.5)
        let wrap = session.advance(by: 0.01)
        #expect(wrap == [.looped])
        #expect(session.loopsCompleted == 1)
        // The loop starts again 1 s before its start (the lead-in, capped at 1 s): 0.0.
        #expect(near(session.songTime, 0.0))
        #expect(session.status(ofNote: 0) == .upcoming)
        _ = session.advance(by: 0.14)
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.01)
        #expect(session.songTime == 1.0 && session.isWaiting && session.pendingKeys == [60])

        // A second round; this time the wrap and the slide to 1.0 come in one call.
        for key in [60, 62] {
            _ = session.keyDown(key)
            _ = session.advance(by: 10)
        }
        _ = session.keyDown(64)
        let secondWrap = session.advance(by: 10)
        #expect(secondWrap == [.looped])
        #expect(session.loopsCompleted == 2)
        #expect(session.songTime == 1.0 && session.pendingKeys == [60])
        #expect(!session.isFinished)
    }

    @Test func aSeekMidSlideStartsANewSlideOf150MillisecondsFromTheNewPlace() throws {
        let song = try makeSong([note(60, 0), note(62, 3)])
        var session = PracticeSession(song: song, settings: settings(.pace))
        _ = session.keyDown(60)
        _ = session.advance(by: 0.075)
        #expect(near(session.songTime, 1.5))

        let jumped = session.seek(to: 2.0)
        #expect(jumped.isEmpty)
        #expect(session.songTime == 2.0 && !session.isWaiting)
        // Still heading for 3.0, now 1 song second in 0.15 s; the old slide would be there after 0.05 s.
        _ = session.advance(by: 0.14)
        #expect(near(session.songTime, 2.0 + 0.14 / 0.15))
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.01)
        #expect(session.songTime == 3.0 && session.isWaiting && session.pendingKeys == [62])
    }

    @Test func switchingFromWaitToPaceAndBackCarriesOnFromTheSameStep() throws {
        let song = try makeSong([note(60, 0), note(62, 1), note(64, 2), note(65, 3)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.keyDown(60)
        _ = session.advance(by: 0.5)
        #expect(near(session.songTime, 0.5))

        var pace = session.settings
        pace.mode = .pace
        let toPace = session.apply(pace)
        #expect(toPace.isEmpty)
        // A new slide from 0.5 to the step at 1.0.
        _ = session.advance(by: 0.14)
        #expect(!session.isWaiting)
        _ = session.advance(by: 0.01)
        #expect(session.songTime == 1.0 && session.pendingKeys == [62])
        _ = session.keyDown(62)
        _ = session.advance(by: 0.075) // half the slide to 2.0
        #expect(near(session.songTime, 1.5))

        var wait = session.settings
        wait.mode = .wait
        let toWait = session.apply(wait)
        #expect(toWait.isEmpty)
        // Back at speed 1: 0.25 s later the song is at 1.75, and it waits at 2.0.
        _ = session.advance(by: 0.25)
        #expect(near(session.songTime, 1.75))
        _ = session.advance(by: 1)
        #expect(session.songTime == 2.0 && session.pendingKeys == [64])
        #expect(session.hitCount == 2 && session.wrongCount == 0)
        #expect(session.status(ofNote: 0) == .hit && session.status(ofNote: 1) == .hit)
        #expect(session.status(ofNote: 2) == .upcoming)
    }

    @Test func switchingOutOfPaceSilencesANoteStillInItsMinimumTime() throws {
        let song = try makeSong([note(72, 0), note(74, 3), note(48, 0.5, 0.1, hand: .left)])
        var session = PracticeSession(song: song, settings: settings(.pace, hands: .right))
        _ = session.keyDown(72)
        let slide = session.advance(by: 0.15)
        #expect(slide == [.autoOn(midi: 48, velocity: 80)])

        var wait = session.settings
        wait.mode = .wait
        let switched = session.apply(wait)
        #expect(switched == [.autoOff(midi: 48)])
        let later = session.advance(by: 10)
        #expect(later.isEmpty)
        #expect(session.songTime == 3.0 && session.pendingKeys == [74])
    }

    // MARK: Odd input and a whole run

    @Test func advancingByNothingOrANegativeOrEndlessAmountMovesNothing() throws {
        let song = try makeSong([note(60, 0)])
        var session = PracticeSession(song: song, settings: settings(.pace, leadIn: 2))
        for seconds in [0, -4, .nan, .infinity] {
            let events = session.advance(by: seconds)
            #expect(events.isEmpty)
            #expect(session.songTime == -2.0)
        }
    }

    @Test func aWholeOneHandRunInFramesSoundsEveryOtherHandNoteOnceAndEndsSilent() throws {
        var notes: [Note] = []
        for beat in 0..<30 {
            let time = Double(beat) * 0.5
            notes.append(note(60 + beat % 7, time, 0.4))
            // Two left keys taking turns, each still sounding when it comes back.
            notes.append(note(40 + beat % 2, time, 1.0, hand: .left))
        }
        let song = try makeSong(notes)
        var session = PracticeSession(song: song, settings: settings(.pace, hands: .right, leadIn: 2))
        var sounding = Set<Int>()
        var onCount = 0
        var finished = 0
        var framesRun = 0
        while !session.isFinished, framesRun < 10_000 {
            framesRun += 1
            var events = session.advance(by: frame)
            if session.isWaiting {
                for key in session.pendingKeys.sorted() {
                    events += session.keyDown(key)
                }
            }
            for event in events {
                switch event {
                case let .autoOn(midi, _):
                    #expect(!sounding.contains(midi), "\(midi) switched on twice")
                    sounding.insert(midi)
                    onCount += 1
                case let .autoOff(midi):
                    #expect(sounding.contains(midi), "\(midi) switched off while silent")
                    sounding.remove(midi)
                case .finished:
                    finished += 1
                case .wrong:
                    Issue.record("a pending key counted as wrong")
                default:
                    break
                }
            }
        }
        #expect(session.isFinished)
        #expect(finished == 1)
        #expect(onCount == 30)
        #expect(sounding.isEmpty)
        #expect(session.hitCount == 30 && session.wrongCount == 0)
        // 31 slides (the count-in, 29 gaps, the run to the end) of 9 frames each, whatever the song's length.
        #expect(framesRun < 31 * 10)
    }
}
