import Foundation
import Testing
import PianoCore

@Suite("Song loading")
struct SongLoadingTests {
    private func json(notes: String, extra: String = "") -> Data {
        Data("""
        {"title":"T","artist":"A","source":"abc","fps":60,
         "notes":[\(notes)],"bars":[-0.021,3.67],"lowestMidi":42,"highestMidi":88\(extra)}
        """.utf8)
    }

    @Test func loadsASongSortsItAndIgnoresUnknownKeys() throws {
        let data = json(
            notes: """
            {"midi":81,"hand":"R","start":0,"dur":0.45},
            {"midi":54,"hand":"L","start":0,"dur":1.833,"finger":3,"fingerFixed":true},
            {"midi":80,"hand":"R","start":0.45,"dur":0.45,"somethingNew":[1,2]}
            """,
            extra: #","tempoBpm":65"#
        )
        let song = try Song.load(from: data)
        #expect(song.title == "T")
        #expect(song.artist == "A")
        #expect(song.source == "abc")
        #expect(song.fps == 60)
        #expect(song.bars == [-0.021, 3.67])
        #expect(song.lowestMidi == 42)
        #expect(song.highestMidi == 88)
        // Sorted by start, then midi: the left-hand 54 comes before the right-hand 81 at t = 0.
        #expect(song.notes.map(\.midi) == [54, 81, 80])
        #expect(song.notes[0].hand == .left)
        #expect(song.notes[0].finger == 3)
        #expect(song.notes[1].finger == nil)
        #expect(near(song.endTime, 1.833))
        #expect(near(song.maxNoteDuration, 1.833))
    }

    @Test func roundTripsThroughJSON() throws {
        let song = try makeSong([note(60, 0), note(48, 0, 2, hand: .left)])
        let data = try JSONEncoder().encode(song)
        #expect(try Song.load(from: data) == song)
    }

    @Test func rejectsAnEmptyNoteList() {
        #expect(throws: SongError.noNotes) {
            try Song.load(from: json(notes: ""))
        }
    }

    @Test func rejectsMidiOutsidePianoRange() {
        #expect(throws: SongError.midiOutOfRange(noteIndex: 1, midi: 20)) {
            try Song.load(from: json(notes: #"{"midi":60,"hand":"R","start":0,"dur":1},{"midi":20,"hand":"R","start":1,"dur":1}"#))
        }
        #expect(throws: SongError.midiOutOfRange(noteIndex: 0, midi: 109)) {
            try Song.load(from: json(notes: #"{"midi":109,"hand":"R","start":0,"dur":1}"#))
        }
    }

    @Test func acceptsTheEdgesOfThePianoRange() throws {
        let song = try Song.load(from: json(notes: #"{"midi":21,"hand":"L","start":0,"dur":1},{"midi":108,"hand":"R","start":0,"dur":1}"#))
        #expect(song.notes.count == 2)
    }

    @Test func rejectsANegativeDuration() {
        #expect(throws: SongError.negativeDuration(noteIndex: 0, dur: -0.5)) {
            try Song.load(from: json(notes: #"{"midi":60,"hand":"R","start":0,"dur":-0.5}"#))
        }
    }

    @Test func rejectsAHandOtherThanLOrR() {
        #expect(throws: SongError.invalidHand(noteIndex: 0, value: "B")) {
            try Song.load(from: json(notes: #"{"midi":60,"hand":"B","start":0,"dur":1}"#))
        }
    }

    @Test func errorsDescribeTheProblem() {
        #expect(SongError.noNotes.description.contains("no notes"))
        #expect(SongError.midiOutOfRange(noteIndex: 3, midi: 130).description.contains("130"))
        #expect(SongError.midiOutOfRange(noteIndex: 3, midi: 130).description.contains("Note 3"))
        #expect(SongError.negativeDuration(noteIndex: 2, dur: -1).description.contains("negative"))
        #expect(SongError.invalidHand(noteIndex: 4, value: "X").description.contains("\"X\""))
        #expect(SongError.noNotes.localizedDescription.contains("no notes"))
    }

    @Test func theMemberwiseInitAppliesTheSameChecks() {
        #expect(throws: SongError.noNotes) { try Song(notes: []) }
        #expect(throws: SongError.midiOutOfRange(noteIndex: 0, midi: 10)) { try Song(notes: [note(10, 0)]) }
        #expect(throws: SongError.negativeDuration(noteIndex: 0, dur: -1)) { try Song(notes: [note(60, 0, -1)]) }
    }

    @Test func rangeDefaultsToTheNotesWhenTheFileOmitsIt() throws {
        let data = Data(#"{"notes":[{"midi":50,"hand":"L","start":0,"dur":1},{"midi":70,"hand":"R","start":1,"dur":1}]}"#.utf8)
        let song = try Song.load(from: data)
        #expect(song.lowestMidi == 50)
        #expect(song.highestMidi == 70)
    }
}

@Suite("Song.notes(overlapping:)")
struct OverlapTests {
    @Test func findsNotesThatOverlapTheRangeIncludingLongOnesStartedEarlier() throws {
        let song = try makeSong([
            note(60, 0, 10),
            note(62, 5, 1),
            note(64, 20, 1),
        ])
        #expect(song.notes(overlapping: 7...8).map(\.index) == [0])
        #expect(song.notes(overlapping: 5...5.5).map(\.index) == [0, 1])
        #expect(song.notes(overlapping: 10...20).map(\.index) == [0, 2])
        #expect(song.notes(overlapping: 11...19).isEmpty)
        #expect(song.notes(overlapping: 6...6).map(\.index) == [0, 1])
        #expect(song.notes(overlapping: -5...(-1)).isEmpty)
    }

    @Test func returnsTheNoteTooAndMatchesAFullScan() throws {
        // A deterministic pseudo-random song of 400 notes, some long.
        var seed: UInt64 = 12345
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        var notes: [Note] = []
        for _ in 0..<400 {
            notes.append(note(21 + Int(next() * 87), next() * 200, next() < 0.1 ? next() * 15 : next()))
        }
        let song = try makeSong(notes)
        for query in stride(from: -5.0, through: 210.0, by: 3.7) {
            let range = query...(query + 2.5)
            let fast = song.notes(overlapping: range)
            let slow = song.notes.enumerated().filter { $0.element.start <= range.upperBound && $0.element.end >= range.lowerBound }
            #expect(fast.map(\.index) == slow.map(\.offset))
            #expect(fast.allSatisfy { $0.note == song.notes[$0.index] })
        }
    }
}
