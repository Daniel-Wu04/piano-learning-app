import Foundation

/// Which hand plays a note. The song file spells these "L" and "R".
public enum Hand: String, Codable, Sendable, Equatable {
    case left = "L"
    case right = "R"
}

/// One note of a song. Times are seconds from the start of the song.
public struct Note: Codable, Sendable, Equatable {
    public var midi: Int
    public var hand: Hand
    public var start: Double
    public var dur: Double
    /// Finger 1 (thumb) ... 5 (little finger), when the song file has fingering.
    public var finger: Int?

    public var end: Double { start + dur }

    public init(midi: Int, hand: Hand, start: Double, dur: Double, finger: Int? = nil) {
        self.midi = midi
        self.hand = hand
        self.start = start
        self.dur = dur
        self.finger = finger
    }
}

/// Why a song file was refused. Each case carries the position of the offending note.
public enum SongError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    case noNotes
    case midiOutOfRange(noteIndex: Int, midi: Int)
    case negativeDuration(noteIndex: Int, dur: Double)
    case invalidHand(noteIndex: Int, value: String)

    public var errorDescription: String? {
        switch self {
        case .noNotes:
            return "The song has no notes."
        case let .midiOutOfRange(index, midi):
            return "Note \(index) has MIDI number \(midi), outside the piano range \(Song.midiRange.lowerBound)...\(Song.midiRange.upperBound)."
        case let .negativeDuration(index, dur):
            return "Note \(index) has a negative duration (\(dur) s)."
        case let .invalidHand(index, value):
            return "Note \(index) has hand \"\(value)\"; it must be \"L\" or \"R\"."
        }
    }

    public var description: String { errorDescription ?? "Invalid song." }
}

/// A song: notes sorted by start then midi, plus bar lines and the pitch range.
public struct Song: Codable, Sendable, Equatable {
    /// The 88 keys of a piano, A0 ... C8.
    public static let midiRange: ClosedRange<Int> = 21...108

    public let title: String
    public let artist: String
    public let source: String
    public let fps: Double
    /// Sorted by start, then midi.
    public let notes: [Note]
    /// Bar-line times in seconds.
    public let bars: [Double]
    public let lowestMidi: Int
    public let highestMidi: Int
    /// Longest note duration; bounds how far back `notes(overlapping:)` must look.
    public let maxNoteDuration: Double
    /// When the last note ends.
    public let endTime: Double

    /// Builds a song, sorting the notes and rejecting an empty list, a midi number
    /// outside 21...108 and a negative duration. When `lowestMidi` / `highestMidi`
    /// are not given they are taken from the notes.
    public init(
        title: String = "",
        artist: String = "",
        source: String = "",
        fps: Double = 60,
        notes: [Note],
        bars: [Double] = [],
        lowestMidi: Int? = nil,
        highestMidi: Int? = nil
    ) throws {
        guard !notes.isEmpty else { throw SongError.noNotes }
        for (index, note) in notes.enumerated() {
            try Song.validate(note, at: index)
        }
        let sorted = notes.sorted { a, b in
            a.start != b.start ? a.start < b.start : a.midi < b.midi
        }
        self.title = title
        self.artist = artist
        self.source = source
        self.fps = fps
        self.notes = sorted
        self.bars = bars
        self.lowestMidi = lowestMidi ?? sorted.map(\.midi).min() ?? Song.midiRange.lowerBound
        self.highestMidi = highestMidi ?? sorted.map(\.midi).max() ?? Song.midiRange.upperBound
        self.maxNoteDuration = sorted.map(\.dur).max() ?? 0
        self.endTime = sorted.map(\.end).max() ?? 0
    }

    /// Loads a song file (JSON). Unknown keys are ignored. Throws `SongError` for a
    /// bad song, or a `DecodingError` when the JSON itself is malformed.
    public static func load(from data: Data) throws -> Song {
        try JSONDecoder().decode(Song.self, from: data)
    }

    private static func validate(_ note: Note, at index: Int) throws {
        guard midiRange.contains(note.midi) else {
            throw SongError.midiOutOfRange(noteIndex: index, midi: note.midi)
        }
        guard note.dur >= 0 else {
            throw SongError.negativeDuration(noteIndex: index, dur: note.dur)
        }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case title, artist, source, fps, notes, bars, lowestMidi, highestMidi
    }

    /// The note as written in the file, before the hand letter is checked.
    private struct RawNote: Decodable {
        let midi: Int
        let hand: String
        let start: Double
        let dur: Double
        let finger: Int?
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode([RawNote].self, forKey: .notes)
        guard !raw.isEmpty else { throw SongError.noNotes }
        var notes: [Note] = []
        notes.reserveCapacity(raw.count)
        for (index, r) in raw.enumerated() {
            guard let hand = Hand(rawValue: r.hand) else {
                throw SongError.invalidHand(noteIndex: index, value: r.hand)
            }
            let note = Note(midi: r.midi, hand: hand, start: r.start, dur: r.dur, finger: r.finger)
            try Song.validate(note, at: index)
            notes.append(note)
        }
        try self.init(
            title: container.decodeIfPresent(String.self, forKey: .title) ?? "",
            artist: container.decodeIfPresent(String.self, forKey: .artist) ?? "",
            source: container.decodeIfPresent(String.self, forKey: .source) ?? "",
            fps: container.decodeIfPresent(Double.self, forKey: .fps) ?? 60,
            notes: notes,
            bars: container.decodeIfPresent([Double].self, forKey: .bars) ?? [],
            lowestMidi: container.decodeIfPresent(Int.self, forKey: .lowestMidi),
            highestMidi: container.decodeIfPresent(Int.self, forKey: .highestMidi)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encode(source, forKey: .source)
        try container.encode(fps, forKey: .fps)
        try container.encode(notes, forKey: .notes)
        try container.encode(bars, forKey: .bars)
        try container.encode(lowestMidi, forKey: .lowestMidi)
        try container.encode(highestMidi, forKey: .highestMidi)
    }

    // MARK: Lookup for the UI

    /// Index of the first note whose start is at or after `time` (`notes.count` if none).
    /// Binary search over the start-sorted notes.
    func firstNoteIndex(startingAtOrAfter time: Double) -> Int {
        var low = 0
        var high = notes.count
        while low < high {
            let mid = (low + high) / 2
            if notes[mid].start < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// Notes that overlap the closed time range (a note ending exactly at the lower bound
    /// counts), in song order, with their index in `notes`.
    ///
    /// Cheap enough to call every frame: a binary search finds the first note that could
    /// reach the range (its start is at least `range.lowerBound - maxNoteDuration`), then
    /// only notes starting before `range.upperBound` are visited.
    public func notes(overlapping range: ClosedRange<Double>) -> [(index: Int, note: Note)] {
        var result: [(index: Int, note: Note)] = []
        var index = firstNoteIndex(startingAtOrAfter: range.lowerBound - maxNoteDuration)
        while index < notes.count {
            let note = notes[index]
            if note.start > range.upperBound { break }
            if note.end >= range.lowerBound {
                result.append((index: index, note: note))
            }
            index += 1
        }
        return result
    }
}
