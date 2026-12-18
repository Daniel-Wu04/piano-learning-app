import Testing
import PianoCore

@Suite("Auto notes, listen mode and speed")
struct AutoNotesTests {
    @Test func listenPlaysEverythingInTimeOrderAndFinishes() throws {
        let song = try makeSong([
            note(48, 0, 2, hand: .left),
            note(60, 0, 1),
            note(64, 0.5, 1),
            note(67, 0.5, 0.25),
        ])
        var session = PracticeSession(song: song, settings: settings(.listen))
        #expect(session.playerNoteCount == 0)
        // One call crosses every note start; events come out in song-time order.
        let events = session.advance(by: 10)
        #expect(events == [
            .autoOn(midi: 48, velocity: 80),
            .autoOn(midi: 60, velocity: 80),
            .autoOn(midi: 64, velocity: 80),
            .autoOn(midi: 67, velocity: 80),
            .autoOff(midi: 67), // 0.75
            .autoOff(midi: 60), // 1.0
            .autoOff(midi: 64), // 1.5
            .autoOff(midi: 48), // 2.0
            .finished(Summary(wrongCount: 0, hitCount: 0, missCount: 0, playerNoteCount: 0, scorePercent: 0)),
        ])
        #expect(session.isFinished)
        #expect(session.advance(by: 10).isEmpty)
    }

    @Test func listenIgnoresKeyPresses() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        #expect(session.keyDown(60).isEmpty)
        #expect(session.keyDown(61).isEmpty)
        #expect(session.wrongCount == 0 && session.hitCount == 0)
    }

    @Test func oneHandPracticePlaysTheOtherHandInOrder() throws {
        let song = try makeSong([
            note(48, 0, 0.5, hand: .left),
            note(52, 0.5, 0.5, hand: .left),
            note(55, 1, 0.5, hand: .left),
            note(72, 2, 0.5, hand: .right),
        ])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(session.playerNoteCount == 1)
        let events = session.advance(by: 10)
        #expect(events == [
            .autoOn(midi: 48, velocity: 80),
            .autoOff(midi: 48),
            .autoOn(midi: 52, velocity: 80),
            .autoOff(midi: 52),
            .autoOn(midi: 55, velocity: 80),
            .autoOff(midi: 55),
        ])
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [72])

        // And the other way round: the right hand is played for you.
        var leftHand = PracticeSession(song: song, settings: settings(.wait, hands: .left))
        #expect(leftHand.playerNoteCount == 3)
        #expect(leftHand.advance(by: 10).isEmpty) // the first step is at time 0, so it waits at once
        #expect(leftHand.isWaiting)
        #expect(leftHand.pendingKeys == [48])
    }

    @Test func autoNotesAtTheSameTimeAsAStepSoundWhenTheStepIsReached() throws {
        // The left-hand note starts together with the step: it sounds on arrival, then the song waits.
        let song = try makeSong([note(48, 1, 1, hand: .left), note(72, 1, 1, hand: .right)])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(session.advance(by: 5) == [.autoOn(midi: 48, velocity: 80)])
        #expect(session.isWaiting)
    }

    @Test func theSameKeyRestartingWhileSoundingGoesOffThenOn() throws {
        let song = try makeSong([
            note(60, 0, 2),
            note(60, 1, 0.5), // starts while the first is still sounding
        ])
        var session = PracticeSession(song: song, settings: settings(.listen))
        let events = session.advance(by: 10)
        #expect(events == [
            .autoOn(midi: 60, velocity: 80),
            .autoOff(midi: 60),
            .autoOn(midi: 60, velocity: 80),
            .autoOff(midi: 60), // 1.5, end of the second note; the first one's end is not repeated
            .finished(Summary(wrongCount: 0, hitCount: 0, missCount: 0, playerNoteCount: 0, scorePercent: 0)),
        ])
    }

    @Test func noKeyIsEverSwitchedOnTwiceWithoutOffInBetween() throws {
        // Many overlapping repeats of a few keys.
        var notes: [Note] = []
        for index in 0..<60 {
            notes.append(note(60 + index % 3, Double(index) * 0.2, 0.7))
        }
        let song = try makeSong(notes)
        var session = PracticeSession(song: song, settings: settings(.listen))
        var sounding = Set<Int>()
        var onCount = 0
        var finished = 0
        while !session.isFinished {
            for event in session.advance(by: 0.13) {
                switch event {
                case let .autoOn(midi, _):
                    #expect(!sounding.contains(midi))
                    sounding.insert(midi)
                    onCount += 1
                case let .autoOff(midi):
                    #expect(sounding.contains(midi))
                    sounding.remove(midi)
                case .finished:
                    finished += 1
                default:
                    break
                }
            }
        }
        #expect(onCount == notes.count)
        #expect(sounding.isEmpty)
        #expect(finished == 1)
    }

    @Test func speedHalfTakesTwiceTheRealTime() throws {
        let song = try makeSong([note(60, 1, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen, speed: 0.5))
        #expect(session.advance(by: 1.0).isEmpty)
        #expect(near(session.songTime, 0.5))
        // 2.0 real seconds = 1.0 song seconds: the note starts now, not at 1.0 real seconds.
        #expect(session.advance(by: 1.0) == [.autoOn(midi: 60, velocity: 80)])
        #expect(near(session.songTime, 1.0))
        #expect(session.advance(by: 1.9).isEmpty)
        #expect(near(session.songTime, 1.95))
        let end = session.advance(by: 0.2)
        #expect(end.first == .autoOff(midi: 60))
        #expect(session.isFinished)
    }

    @Test func speedIsClampedTo025Through15() {
        #expect(Settings(speed: 5).speed == 1.5)
        #expect(Settings(speed: 0.1).speed == 0.25)
        #expect(Settings(speed: -3).speed == 0.25)
        #expect(Settings().speed == 1)
        var changed = Settings()
        changed.speed = 9
        #expect(changed.speed == 1.5)
        changed.speed = 0.7
        #expect(changed.speed == 0.7)
        #expect(Settings().leadIn == 2.0)
    }

    @Test func speedAboveOneRunsFaster() throws {
        let song = try makeSong([note(60, 3, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen, speed: 1.5))
        #expect(session.advance(by: 2.0) == [.autoOn(midi: 60, velocity: 80)])
        #expect(near(session.songTime, 3.0))
    }

    @Test func advancingByNothingOrANegativeAmountDoesNothing() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.listen))
        #expect(session.advance(by: 0).isEmpty)
        #expect(session.advance(by: -4).isEmpty)
        #expect(session.advance(by: .nan).isEmpty)
        #expect(session.songTime == 0)
    }
}
