import AVFoundation
import Foundation
import Observation
import OSLog
import PianoCore

/// What the microphone is doing.
enum MicrophoneState: String, Sendable, Equatable {
    /// Not listening, and not trying to.
    case idle
    /// Waiting for the player's answer to the system's permission question.
    case asking
    /// The audio engine runs and its samples reach the listener.
    case listening
    /// The player did not allow the microphone (Settings, Piano).
    case denied
    /// No input to listen to, or the audio system would not start.
    case unavailable
}

/// The microphone as the practice model sees it: a key input that can be told to listen and which
/// keys the song wants next.
@MainActor
protocol MicrophoneInput: KeyInput {
    var state: MicrophoneState { get }
    /// Starts (asking for permission first when needed) or stops listening.
    func setListening(_ on: Bool)
    /// The keys the song wants next; every other key must sound much clearer to be heard.
    func setExpected(_ keys: Set<Int>)
}

/// The iPad's microphone as a third source of key presses, for a piano that is not connected by
/// cable. The app makes one at launch and shares it through the environment.
///
/// Path of a sample: an `AVAudioEngine` input tap (on an audio thread) copies channel 0 of each
/// buffer and hands the copy to `MicWorker`'s serial queue, the only place that calls the
/// `PianoListener`. The keys it hears go through an `AsyncStream` to one task on the main actor,
/// which delivers `.down` to the handler and `.up` `pressDuration` seconds later (the listener
/// only hears where a note starts).
///
/// Nothing here runs on the main actor's behalf off it: the tap block, the queue blocks and the
/// notification observers are made in nonisolated code and capture only `Sendable` values (the
/// worker, the stream's continuation, numbers), never this object.
@MainActor
@Observable
final class MicInput: MicrophoneInput {
    /// How long a heard key stays down, in seconds.
    static let pressDuration = 0.3
    /// The I/O buffer asked for, in seconds (the system may give another).
    static let preferredIOBufferDuration = 0.005
    /// Frames per tap buffer asked for (the system may choose another size).
    static let tapBufferSize: AVAudioFrameCount = 1024

    private(set) var state: MicrophoneState = .idle

    @ObservationIgnored private var handler: (@MainActor (KeyEvent) -> Void)?
    /// The last value given to `setListening`.
    @ObservationIgnored private var wanted = false
    /// A permission request is open: no second one is made meanwhile.
    @ObservationIgnored private var isAsking = false
    /// Torn down by an interruption that has not ended yet.
    @ObservationIgnored private var interrupted = false
    /// The engine of the current start; nil while not listening. A new one at every start.
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var tapInstalled = false
    @ObservationIgnored private var sessionIsActive = false
    @ObservationIgnored private var engineObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var sessionObservers: [any NSObjectProtocol] = []
    /// Counts the starts. Blocks and heard keys of an older start are dropped.
    @ObservationIgnored private var generation = 0
    /// Keys delivered as down and not yet up, with the number of the press that holds each.
    @ObservationIgnored private var downKeys: [Int: Int] = [:]
    @ObservationIgnored private var pressCount = 0
    @ObservationIgnored private var reader: Task<Void, Never>?
    private let worker: MicWorker
    private let log: MicLog
    private let continuation: AsyncStream<MicIncoming>.Continuation

    /// `verbose` (`-miclog`): one log line per heard key, and every `mic:` line also to standard error.
    init(verbose: Bool = false) {
        let (stream, continuation) = AsyncStream.makeStream(of: MicIncoming.self)
        let log = MicLog(verbose: verbose)
        self.continuation = continuation
        self.log = log
        self.worker = MicWorker(continuation: continuation, log: log)
        sessionObservers = Self.observeSession(sending: continuation)
        reader = Task { @MainActor [weak self] in
            for await incoming in stream {
                self?.receive(incoming)
            }
        }
    }

    // MARK: KeyInput

    func start(delivering handler: @escaping @MainActor (KeyEvent) -> Void) {
        self.handler = handler
    }

    /// Stops listening (the keys still down get their `.up` first), then stops delivering.
    func stop() {
        setListening(false)
        handler = nil
    }

    // MARK: MicrophoneInput

    func setListening(_ on: Bool) {
        guard on != wanted else { return }
        wanted = on
        if on {
            begin()
        } else {
            interrupted = false
            tearDown()
        }
    }

    /// Forwarded to the listener's queue; the last value also holds for the next start.
    func setExpected(_ keys: Set<Int>) {
        worker.setExpected(keys)
    }

    // MARK: Starting

    /// Starts listening when the permission allows it, asking for it the first time.
    private func begin() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            startEngine()
        case .denied:
            setState(.denied)
        case .undetermined:
            setState(.asking)
            guard !isAsking else { return }
            isAsking = true
            Task { @MainActor [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                self?.permissionAnswered(granted)
            }
        @unknown default:
            log.error("mic: unknown record permission \(AVAudioApplication.shared.recordPermission.rawValue)")
            setState(.unavailable)
        }
    }

    private func permissionAnswered(_ granted: Bool) {
        isAsking = false
        // `setListening(false)` came while the question was open: the answer starts nothing.
        guard wanted else { return }
        if granted {
            startEngine()
        } else {
            setState(.denied)
        }
    }

    /// Session, engine and tap. Any error tears everything down again and leaves `.unavailable`.
    private func startEngine() {
        guard engine == nil else { return }
        generation += 1
        let generation = generation
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            do {
                try session.setPreferredIOBufferDuration(Self.preferredIOBufferDuration)
            } catch {
                log.line("mic: I/O buffer of \(Self.preferredIOBufferDuration) s refused: \(error)")
            }
            try session.setActive(true)
            sessionIsActive = true

            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                tearDown(settingState: .unavailable, detail: "rate=\(Int(format.sampleRate)) channels=\(format.channelCount)")
                return
            }
            worker.begin(generation: generation, sampleRate: format.sampleRate)
            input.installTap(onBus: 0, bufferSize: Self.tapBufferSize, format: format, block: worker.tapBlock(generation: generation))
            tapInstalled = true
            engineObserver = Self.observeConfigurationChange(of: engine, generation: generation, sending: continuation)
            engine.prepare()
            try engine.start()

            interrupted = false
            let io = String(format: "%.4f", session.ioBufferDuration)
            let latency = String(format: "%.4f", session.inputLatency)
            setState(.listening, detail: "rate=\(Int(format.sampleRate)) channels=\(format.channelCount) io=\(io) inputLatency=\(latency)")
        } catch {
            log.error("mic: could not start: \(error)")
            tearDown(settingState: .unavailable)
        }
    }

    // MARK: Stopping

    /// Removes the tap, stops and drops the engine, deactivates the session and lets go of every key
    /// still down. The state becomes `next` (a `.denied` state stays when `next` is `.idle`).
    /// `wanted` is left as it is.
    private func tearDown(settingState next: MicrophoneState = .idle, detail: String? = nil) {
        worker.end()
        if let engine {
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
        }
        tapInstalled = false
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        engine = nil
        if sessionIsActive {
            sessionIsActive = false
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                log.error("mic: could not deactivate the audio session: \(error)")
            }
        }
        if !(next == .idle && state == .denied) { setState(next, detail: detail) }
        releaseAllKeys()
    }

    /// Tears down and, when listening is still wanted, starts again (with the format there is now).
    private func rebuild() {
        tearDown()
        if wanted { begin() }
    }

    // MARK: Events

    private func receive(_ incoming: MicIncoming) {
        switch incoming {
        case let .heard(generation, keys):
            guard generation == self.generation, state == .listening else { return }
            for key in keys { hear(key) }
        case let .configurationChanged(generation):
            guard generation == self.generation, engine != nil else { return }
            log.line("mic: audio configuration changed")
            rebuild()
        case .interruptionBegan:
            guard engine != nil else { return }
            log.line("mic: interruption began")
            tearDown()
            interrupted = true
        case let .interruptionEnded(shouldResume):
            guard interrupted else { return }
            log.line("mic: interruption ended shouldResume=\(shouldResume)")
            interrupted = false
            if wanted { begin() }
        case .mediaServicesReset:
            guard engine != nil else { return }
            log.line("mic: media services were reset")
            rebuild()
        }
    }

    /// `.down` now and `.up` `pressDuration` later. A key heard again while down gets its `.up` at
    /// once, then `.down`, and its time starts again: an older timer never ends a newer press.
    private func hear(_ key: HeardKey) {
        if log.verbose {
            log.line("mic: heard midi=\(key.midi) expected=\(key.expected) strength=\(String(format: "%.2f", Double(key.strength)))")
        }
        let midi = key.midi
        if downKeys[midi] != nil { handler?(.up(midi)) }
        pressCount += 1
        let press = pressCount
        downKeys[midi] = press
        handler?(.down(midi))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.pressDuration))
            self?.release(midi, press: press)
        }
    }

    private func release(_ midi: Int, press: Int) {
        guard downKeys[midi] == press else { return }
        downKeys[midi] = nil
        handler?(.up(midi))
    }

    private func releaseAllKeys() {
        let keys = downKeys.keys.sorted()
        downKeys = [:]
        for midi in keys { handler?(.up(midi)) }
    }

    private func setState(_ newState: MicrophoneState, detail: String? = nil) {
        guard newState != state else { return }
        state = newState
        log.line("mic: \(newState.rawValue)" + (detail.map { " \($0)" } ?? ""))
    }

    // MARK: Observers (nonisolated: their blocks run on the system's queues)

    /// Interruptions and media services resets of the app's audio session, for its whole life.
    private nonisolated static func observeSession(
        sending continuation: AsyncStream<MicIncoming>.Continuation
    ) -> [any NSObjectProtocol] {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let interruption = center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = rawType.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            if type == .began {
                continuation.yield(.interruptionBegan)
            } else if type == .ended {
                let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                continuation.yield(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
            }
        }
        let reset = center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { _ in
            continuation.yield(.mediaServicesReset)
        }
        return [interruption, reset]
    }

    /// The engine of start `generation` stopped itself because the input hardware changed.
    private nonisolated static func observeConfigurationChange(
        of engine: AVAudioEngine,
        generation: Int,
        sending continuation: AsyncStream<MicIncoming>.Continuation
    ) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            continuation.yield(.configurationChanged(generation: generation))
        }
    }
}

/// What the audio thread, the listener's queue and the notification observers hand to the main actor.
private enum MicIncoming: Sendable {
    case heard(generation: Int, keys: [HeardKey])
    case configurationChanged(generation: Int)
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case mediaServicesReset
}

/// Owns the `PianoListener` and the serial queue that is the only place it is used. Every mutable
/// property is read and written on `queue` only, which is what makes the `@unchecked Sendable` true.
private final class MicWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.pianolearning.ipad.mic")
    private let continuation: AsyncStream<MicIncoming>.Continuation
    private let log: MicLog

    // On `queue` only:
    private var listener: PianoListener?
    private var generation = 0
    /// The last set given to `setExpected`; nil until the first (the listener then listens blind).
    private var expected: Set<Int>?
    private var sawFirstBlock = false

    init(continuation: AsyncStream<MicIncoming>.Continuation, log: MicLog) {
        self.continuation = continuation
        self.log = log
    }

    /// A new listener for start `generation`, told what is expected so far.
    func begin(generation: Int, sampleRate: Double) {
        queue.async { [self] in
            let listener = PianoListener(settings: ListenerSettings(sampleRate: sampleRate))
            if let expected { listener.setExpected(expected) }
            self.listener = listener
            self.generation = generation
            sawFirstBlock = false
        }
    }

    /// Drops the listener: blocks still on their way are ignored.
    func end() {
        queue.async { [self] in
            listener = nil
        }
    }

    func setExpected(_ keys: Set<Int>) {
        queue.async { [self] in
            expected = keys
            listener?.setExpected(keys)
        }
    }

    /// The tap block of start `generation`. It runs on an audio thread: it copies channel 0 of the
    /// buffer (the buffer is not `Sendable` and is reused) and hands the copy to the queue.
    func tapBlock(generation: Int) -> AVAudioNodeTapBlock {
        { [self] buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            process(samples, generation: generation)
        }
    }

    private func process(_ samples: [Float], generation: Int) {
        queue.async { [self] in
            guard generation == self.generation, let listener else { return }
            if !sawFirstBlock {
                sawFirstBlock = true
                log.line("mic: first block frames=\(samples.count)")
            }
            let heard = listener.process(samples)
            if !heard.isEmpty {
                continuation.yield(.heard(generation: generation, keys: heard))
            }
        }
    }
}

/// The `mic:` log lines (subsystem `app.pianolearning.ipad`, category `mic`). `verbose` (`-miclog`)
/// also writes each line to standard error.
private struct MicLog: Sendable {
    private static let logger = Logger(subsystem: "app.pianolearning.ipad", category: "mic")
    let verbose: Bool

    func line(_ text: String) {
        Self.logger.info("\(text, privacy: .public)")
        echo(text)
    }

    func error(_ text: String) {
        Self.logger.error("\(text, privacy: .public)")
        echo(text)
    }

    private func echo(_ text: String) {
        guard verbose else { return }
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
