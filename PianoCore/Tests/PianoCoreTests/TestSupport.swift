import Foundation
import PianoCore

/// A note with the right hand and half a second by default.
func note(_ midi: Int, _ start: Double, _ dur: Double = 0.5, hand: Hand = .right) -> Note {
    Note(midi: midi, hand: hand, start: start, dur: dur)
}

func makeSong(_ notes: [Note]) throws -> Song {
    try Song(title: "Test", notes: notes)
}

func near(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) < 1e-9
}

/// Settings with no count-in unless a test asks for one.
func settings(
    _ mode: PlayMode = .wait,
    hands: HandSelection = .both,
    speed: Double = 1,
    loop: ClosedRange<Double>? = nil,
    leadIn: Double = 0
) -> Settings {
    Settings(mode: mode, hands: hands, speed: speed, loop: loop, leadIn: leadIn)
}

extension Array where Element == Event {
    var autoOnKeys: [Int] {
        compactMap { event in
            if case let .autoOn(midi, _) = event { return midi }
            return nil
        }
    }

    var autoOffKeys: [Int] {
        compactMap { event in
            if case let .autoOff(midi) = event { return midi }
            return nil
        }
    }

    var finishedSummaries: [Summary] {
        compactMap { event in
            if case let .finished(summary) = event { return summary }
            return nil
        }
    }

    var loopedCount: Int {
        filter { $0 == .looped }.count
    }
}
