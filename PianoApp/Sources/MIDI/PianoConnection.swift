import CoreMIDI
import Foundation
import Observation
import PianoCore

/// The digital piano over USB, through CoreMIDI. It is a key input (key presses on the piano)
/// and a note output (notes the app plays, sent to the piano). The app makes one at launch and
/// shares it through the environment.
///
/// Every MIDI source present is connected, and the list is rebuilt on every setup-change
/// notification, so plugging the piano in after launch, or unplugging and replugging it, needs
/// no restart. Notes go to every MIDI destination on channel 1.
///
/// Order: CoreMIDI calls the receive and notify blocks on threads of its own. Those blocks do
/// nothing but put what arrived, in arrival order, into one `AsyncStream`, and one task on the
/// main actor reads that stream. So key events reach the handler on the main actor in the order
/// CoreMIDI delivered them.
@MainActor
@Observable
final class PianoConnection: NoteOutput, KeyInput {
    /// Display names of the connected MIDI sources. This object makes no virtual endpoints of
    /// its own, so none of the app's own can appear here.
    private(set) var deviceNames: [String] = []
    /// False when the CoreMIDI client could not be made. The on-screen keyboard still works.
    private(set) var isAvailable = true

    /// At least one source is connected.
    var isConnected: Bool { !deviceNames.isEmpty }

    /// The status pill's text: the first device's name, "No piano" or "MIDI unavailable".
    var statusText: String {
        if !isAvailable { return "MIDI unavailable" }
        return deviceNames.first ?? "No piano"
    }

    private let client: MIDIClientRef
    private let inputPort: MIDIPortRef
    private let outputPort: MIDIPortRef
    private let continuation: AsyncStream<MIDIIncoming>.Continuation
    /// `-midilog`: log every received key event and every sent note.
    private let verbose: Bool
    private let log: @MainActor (_ line: String, _ isError: Bool) -> Void
    @ObservationIgnored private var connectedSources: [MIDIEndpointRef] = []
    @ObservationIgnored private var handler: (@MainActor (KeyEvent) -> Void)?
    /// Notes this object turned on and has not turned off yet.
    @ObservationIgnored private var soundingNotes: Set<Int> = []
    @ObservationIgnored private var reader: Task<Void, Never>?

    /// `log` receives one line per log entry; `isError` marks failures. With `verbose`, every
    /// received key event and every sent note is logged too.
    init(verbose: Bool = false, log: @escaping @MainActor (_ line: String, _ isError: Bool) -> Void = { _, _ in }) {
        let (stream, continuation) = AsyncStream.makeStream(of: MIDIIncoming.self)
        self.continuation = continuation
        self.verbose = verbose
        self.log = log

        var setupError: String?
        switch Self.makeClient(sendingTo: continuation) {
        case let .success(endpoints):
            client = endpoints.client
            inputPort = endpoints.input
            outputPort = endpoints.output
        case let .failure(failure):
            client = 0
            inputPort = 0
            outputPort = 0
            setupError = failure.message
        }

        if let setupError {
            isAvailable = false
            log("MIDI unavailable: \(setupError)", true)
            continuation.finish()
            return
        }

        reader = Task { @MainActor [weak self] in
            for await incoming in stream {
                self?.receive(incoming)
            }
        }
        refreshSources()
    }

    deinit {
        continuation.finish()
        if client != 0 { MIDIClientDispose(client) }
    }

    // MARK: KeyInput

    func start(delivering handler: @escaping @MainActor (KeyEvent) -> Void) {
        self.handler = handler
    }

    func stop() {
        handler = nil
    }

    // MARK: NoteOutput

    func noteOn(midi: Int, velocity: Int) {
        soundingNotes.insert(midi)
        let reached = send(MIDIWords.noteOn(midi: midi, velocity: velocity))
        if verbose { log("sent note on \(midi) velocity \(velocity) to \(reached) destination(s)", false) }
    }

    func noteOff(midi: Int) {
        soundingNotes.remove(midi)
        let reached = send(MIDIWords.noteOff(midi: midi))
        if verbose { log("sent note off \(midi) to \(reached) destination(s)", false) }
    }

    /// Note off for every note this object turned on, then controller 123 (all notes off).
    func allNotesOff() {
        let notes = soundingNotes.sorted()
        soundingNotes.removeAll()
        for midi in notes {
            send(MIDIWords.noteOff(midi: midi))
        }
        let reached = send(MIDIWords.allNotesOff())
        if verbose { log("sent all notes off (note off for \(notes)) to \(reached) destination(s)", false) }
    }

    // MARK: Receiving

    private func receive(_ incoming: MIDIIncoming) {
        switch incoming {
        case .setupChanged:
            refreshSources()
        case let .key(event):
            let keyEvent: KeyEvent
            switch event {
            case let .down(midi): keyEvent = .down(midi)
            case let .up(midi): keyEvent = .up(midi)
            }
            if verbose { log("received \(keyEvent)", false) }
            handler?(keyEvent)
        }
    }

    /// Connects every online source not connected yet and drops the ones that went away.
    private func refreshSources() {
        guard isAvailable else { return }
        var present: [(source: MIDIEndpointRef, name: String)] = []
        for index in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(index)
            guard source != 0, !isOffline(source) else { continue }
            present.append((source, displayName(of: source)))
        }

        for source in connectedSources where !present.contains(where: { $0.source == source }) {
            // The source may already be gone; CoreMIDI then reports an error, which is fine.
            MIDIPortDisconnectSource(inputPort, source)
        }
        var connected: [MIDIEndpointRef] = []
        var names: [String] = []
        for entry in present {
            if !connectedSources.contains(entry.source) {
                let status = MIDIPortConnectSource(inputPort, entry.source, nil)
                guard status == noErr else {
                    log("could not connect \"\(entry.name)\": OSStatus \(status)", true)
                    continue
                }
                if verbose { log("connected \"\(entry.name)\"", false) }
            }
            connected.append(entry.source)
            names.append(entry.name)
        }
        if verbose, connected.count < connectedSources.count || names != deviceNames {
            log("sources now \(names)", false)
        }
        connectedSources = connected
        if names != deviceNames { deviceNames = names }
    }

    // MARK: Sending

    private static let eventListWords = MemoryLayout<MIDIEventList>.size / MemoryLayout<UInt32>.size

    /// Sends `words` to every online destination and returns how many it went to.
    @discardableResult
    private func send(_ words: [UInt32]) -> Int {
        guard isAvailable else { return 0 }
        var destinations: [MIDIEndpointRef] = []
        for index in 0..<MIDIGetNumberOfDestinations() {
            let destination = MIDIGetDestination(index)
            guard destination != 0, !isOffline(destination) else { continue }
            destinations.append(destination)
        }
        guard !destinations.isEmpty else { return 0 }

        // The builder's size is the whole list in 32-bit words; anything smaller than one
        // `MIDIEventList` (276 bytes = 69 words) stops the app.
        let list = MIDIEventList.Builder(inProtocol: ._1_0, wordSize: Self.eventListWords)
        list.append(timestamp: 0, words: words)
        var reached = 0
        list.withUnsafePointer { pointer in
            for destination in destinations {
                let status = MIDISendEventList(outputPort, destination, pointer)
                if status == noErr {
                    reached += 1
                } else {
                    log("could not send to \"\(displayName(of: destination))\": OSStatus \(status)", true)
                }
            }
        }
        return reached
    }

    // MARK: Endpoint properties

    private func isOffline(_ endpoint: MIDIEndpointRef) -> Bool {
        var offline: Int32 = 0
        guard MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline) == noErr else { return false }
        return offline != 0
    }

    private func displayName(of endpoint: MIDIEndpointRef) -> String {
        for property in [kMIDIPropertyDisplayName, kMIDIPropertyName] {
            var value: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(endpoint, property, &value) == noErr, let value {
                let name = value.takeRetainedValue() as String
                if !name.isEmpty { return name }
            }
        }
        return "MIDI device"
    }

    // MARK: Setup

    /// Makes the client and both ports. Nonisolated on purpose: the blocks made here run on
    /// CoreMIDI's threads and must not belong to the main actor. They only yield into the
    /// stream, which keeps the order they were called in.
    private nonisolated static func makeClient(
        sendingTo continuation: AsyncStream<MIDIIncoming>.Continuation
    ) -> Result<MIDIEndpoints, MIDISetupFailure> {
        let notify: MIDINotifyBlock = { @Sendable notification in
            switch notification.pointee.messageID {
            case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged:
                continuation.yield(.setupChanged)
            default:
                break
            }
        }
        let receive: MIDIReceiveBlock = { @Sendable eventList, _ in
            for packet in eventList.unsafeSequence() {
                for event in MIDIWords.keyEvents(from: Array(packet.words())) {
                    continuation.yield(.key(event))
                }
            }
        }

        var client = MIDIClientRef()
        var status = MIDIClientCreateWithBlock("PianoApp" as CFString, &client, notify)
        guard status == noErr else {
            return .failure(MIDISetupFailure(message: "MIDIClientCreateWithBlock failed with OSStatus \(status)"))
        }
        var input = MIDIPortRef()
        status = MIDIInputPortCreateWithProtocol(client, "PianoApp input" as CFString, ._1_0, &input, receive)
        guard status == noErr else {
            MIDIClientDispose(client)
            return .failure(MIDISetupFailure(message: "MIDIInputPortCreateWithProtocol failed with OSStatus \(status)"))
        }
        var output = MIDIPortRef()
        status = MIDIOutputPortCreate(client, "PianoApp output" as CFString, &output)
        guard status == noErr else {
            MIDIClientDispose(client)
            return .failure(MIDISetupFailure(message: "MIDIOutputPortCreate failed with OSStatus \(status)"))
        }
        return .success(MIDIEndpoints(client: client, input: input, output: output))
    }
}

/// What CoreMIDI's threads hand to the main actor, in order.
enum MIDIIncoming: Sendable {
    case key(MIDIKeyEvent)
    case setupChanged
}

/// The client and ports `PianoConnection` made.
struct MIDIEndpoints: Sendable {
    let client: MIDIClientRef
    let input: MIDIPortRef
    let output: MIDIPortRef
}

/// Why the CoreMIDI client or a port could not be made.
struct MIDISetupFailure: Error, Sendable {
    let message: String
}
