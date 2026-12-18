import Foundation
import Testing
import PianoCore

/// Where the repo keeps the real song, found from this file so the tests do not depend on
/// the directory they are run from. The folder holds copyrighted data and is not in git.
private let riverSongURL: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // PianoCoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // PianoCore
    .deletingLastPathComponent() // repo root
    .appendingPathComponent("songs/river-flows-in-you.json")

private let riverSongExists = FileManager.default.fileExists(atPath: riverSongURL.path)

@Suite("Whole-song runs")
struct FullRunTests {
    /// Drives a `.wait` run by pressing exactly the keys the session asks for.
    private func playWaitRun(_ song: Song, hands: HandSelection = .both) -> (events: [Event], session: PracticeSession) {
        var session = PracticeSession(song: song, settings: settings(.wait, hands: hands, leadIn: 2))
        var events = session.advance(by: 1000)
        var guardCount = 0
        while !session.isFinished {
            guardCount += 1
            if guardCount > 100_000 { Issue.record("wait run did not finish"); break }
            let keys = session.pendingKeys
            if keys.isEmpty { Issue.record("session is not finished but nothing is pending"); break }
            for key in keys.sorted() { events += session.keyDown(key) }
            events += session.advance(by: 1000)
        }
        return (events, session)
    }

    @Test func aWaitRunWithEveryKeyPressedFinishesWithAFullScore() throws {
        var notes: [Note] = []
        for bar in 0..<40 {
            let t = Double(bar) * 0.5
            notes.append(note(60 + bar % 7, t, 0.5))
            notes.append(note(64, t, 0.25)) // same key in every step: repeated notes
            notes.append(note(40 + bar % 5, t, 2.0, hand: .left))
        }
        let song = try makeSong(notes)
        let result = playWaitRun(song)
        #expect(result.session.isFinished)
        #expect(result.session.hitCount == notes.count)
        #expect(result.session.wrongCount == 0)
        #expect(result.session.scorePercent == 100)
        #expect(result.events.finishedSummaries.count == 1)
        #expect(result.events.autoOnKeys.isEmpty) // both hands are the player's
    }

    @Test func aOneHandWaitRunSoundsEveryNoteOfTheOtherHand() throws {
        var notes: [Note] = []
        for bar in 0..<30 {
            let t = Double(bar) * 0.5
            notes.append(note(60 + bar % 7, t, 0.4))
            notes.append(note(40 + bar % 5, t, 1.0, hand: .left))
        }
        let song = try makeSong(notes)
        let result = playWaitRun(song, hands: .right)
        #expect(result.session.isFinished)
        #expect(result.events.autoOnKeys.count == 30) // the left hand
        #expect(result.session.hitCount == 30)
        #expect(result.session.wrongCount == 0)
    }

    @Test(.enabled(if: riverSongExists, "songs/river-flows-in-you.json is not present"))
    func riverFlowsInYouPlaysEveryNoteInListenMode() throws {
        let song = try Song.load(from: Data(contentsOf: riverSongURL))
        var session = PracticeSession(song: song, settings: Settings(mode: .listen))
        var autoOn = 0
        var autoOff = 0
        var finished = 0
        var sounding = Set<Int>()
        var steps = 0
        while !session.isFinished {
            steps += 1
            if steps > 100_000 { Issue.record("listen run did not finish"); break }
            for event in session.advance(by: 1.0 / 60) {
                switch event {
                case let .autoOn(midi, _):
                    #expect(!sounding.contains(midi), "key \(midi) switched on twice")
                    sounding.insert(midi)
                    autoOn += 1
                case let .autoOff(midi):
                    sounding.remove(midi)
                    autoOff += 1
                case .finished:
                    finished += 1
                default:
                    break
                }
            }
        }
        #expect(autoOn == song.notes.count)
        #expect(autoOff == autoOn)
        #expect(finished == 1)
        #expect(sounding.isEmpty)
    }

    @Test(.enabled(if: riverSongExists, "songs/river-flows-in-you.json is not present"))
    func riverFlowsInYouCanBePlayedThroughInWaitMode() throws {
        let song = try Song.load(from: Data(contentsOf: riverSongURL))
        let result = playWaitRun(song)
        #expect(result.session.isFinished)
        #expect(result.session.hitCount == song.notes.count)
        #expect(result.session.wrongCount == 0)
        #expect(result.session.scorePercent == 100)
    }
}
