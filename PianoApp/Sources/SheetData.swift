import Foundation

// Plain values for the sheet music page: which files make a song's score, how to find the current
// step in `<name>.sheet.json`, which notes are coloured, and what the page says back.
// None of this touches the web view; `SheetView.swift` does that.

/// The three files that make a song's sheet music. They sit side by side: `<name>.json` (the song,
/// also read by the page to match notes), `<name>.musicxml` (the score) and `<name>.sheet.json`
/// (the steps that tie the score to song time). In the bundle they are in `songs/`, or at the top
/// level for the demo.
struct SheetFiles: Sendable, Equatable {
    let songJSON: URL
    let musicXML: URL
    let sheetJSON: URL
}

/// `<name>.sheet.json` as far as the app needs it: the time of each step, in order.
/// The page reads the rest (bars, notes per step) itself.
struct SheetSteps: Sendable, Equatable {
    let times: [Double]

    init(times: [Double]) {
        self.times = times
    }

    /// Reads the step times from the text of a `*.sheet.json` file.
    init(sheetJSON data: Data) throws {
        struct File: Decodable {
            struct Step: Decodable {
                let time: Double
            }

            let steps: [Step]
        }
        self.init(times: try JSONDecoder().decode(File.self, from: data).steps.map(\.time))
    }

    /// The latest step whose time is at or before `songTime`; the first step before the song starts.
    /// The page picks its step the same way, so what this says is what the page shows.
    func index(at songTime: Double) -> Int {
        guard let first = times.first, songTime >= first else { return 0 }
        var low = 0
        var high = times.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if times[middle] <= songTime {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }
}

/// The notes the page draws in colour: indexes into `Song.notes`.
struct SheetNoteStates: Sendable, Equatable {
    var hit: Set<Int> = []
    var missed: Set<Int> = []
}

/// What the practice screen wants the page to show right now.
struct SheetInput: Sendable, Equatable {
    /// Whether "Sheet" is the chosen view. While it is not, the page is told nothing new.
    var isVisible: Bool
    var songTime: Double
    /// Counts seeks, restarts and loops: a change means song time jumped.
    var jumps: Int
    var states: SheetNoteStates
    var fingers: Bool
}

/// A message the page posts with `window.webkit.messageHandlers.sheet.postMessage`.
enum SheetMessage: Equatable {
    /// The page's script has run; `window.sheet` can be called.
    case ready
    /// Something went wrong inside the page.
    case error(String)
    /// The player tapped the score: jump to this song time.
    case seek(Double)

    /// The message for what the page posted; nil for `loaded` (its result comes back from the
    /// `load` call itself) and for anything that is not understood.
    static func parse(_ body: Any) -> SheetMessage? {
        guard let fields = body as? [String: Any], let type = fields["type"] as? String else { return nil }
        switch type {
        case "ready":
            return .ready
        case "error":
            return .error(fields["message"] as? String ?? "Unknown error")
        case "seek":
            guard let time = (fields["time"] as? NSNumber)?.doubleValue, time.isFinite else { return nil }
            return .seek(time)
        default:
            return nil
        }
    }
}

/// What `window.sheet.load` answered, from the JSON text the call returns.
struct SheetLoadResult: Decodable, Equatable {
    let ok: Bool
    let measures: Int?
    let steps: Int?
    let mappedNotes: Int?
    let unmappedNotes: [Int]?
    let error: String?

    /// A refused or failed load.
    static func failure(_ message: String) -> SheetLoadResult {
        SheetLoadResult(ok: false, measures: nil, steps: nil, mappedNotes: nil, unmappedNotes: nil, error: message)
    }

    /// Reads the text the load call returned; anything unreadable counts as a failure.
    static func decode(_ text: String?) -> SheetLoadResult {
        guard let text else { return failure("The page gave no answer.") }
        do {
            return try JSONDecoder().decode(SheetLoadResult.self, from: Data(text.utf8))
        } catch {
            return failure("The page's answer could not be read: \(text)")
        }
    }

    /// `sheet loaded: measures=47 steps=436 mapped=527 unmapped=0`, or `sheet failed: <message>`.
    var logLine: String {
        guard ok else { return "sheet failed: \(error ?? "Unknown error")" }
        return "sheet loaded: measures=\(measures ?? 0) steps=\(steps ?? 0) "
            + "mapped=\(mappedNotes ?? 0) unmapped=\(unmappedNotes?.count ?? 0)"
    }
}
