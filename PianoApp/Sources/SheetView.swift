import OSLog
import SwiftUI
import UIKit
import WebKit

/// The sheet music, in the place of the falling notes: a web view showing the bundled page
/// `SheetWeb/index.html`, which draws the score. This view only passes the page what the practice
/// model knows (song time, which notes were hit or missed, the finger numbers switch); the page
/// draws, scrolls and colours. A tap on the score comes back as a seek, and a finger dragging the
/// score as a scrub (the song follows the finger and lands when it lifts).
///
/// The web view is made once, the first time the view is shown, and stays alive while the screen
/// shows the keys again (the view is only made transparent), so switching back is instant.
struct SheetView: View {
    let model: PracticeModel
    @State private var controller: SheetController

    init(model: PracticeModel, files: SheetFiles) {
        self.model = model
        _controller = State(initialValue: SheetController(
            files: files,
            onSeek: { [model] time in model.seek(to: time) },
            onScrub: { [model] scrub in
                switch scrub {
                case .begin:
                    model.beginScrub()
                case let .move(time):
                    model.scrub(to: time)
                case let .end(time):
                    model.scrub(to: time)
                    model.endScrub()
                }
            },
            onLoad: { [model] result in model.sheetDidFinishLoading(result) }
        ))
    }

    var body: some View {
        // Everything the page needs is read here, so the model's changes redraw this view.
        // While the keys are shown nothing but the finger switch is read: no per-frame work.
        let visible = model.display == .sheet
        let input = SheetInput(
            isVisible: visible,
            songTime: visible ? model.session.songTime : 0,
            jumps: visible ? model.timelineJumps : 0,
            states: visible ? model.sheetNoteStates : SheetNoteStates(),
            fingers: model.showFingerNumbers
        )
        ZStack {
            SheetWebView(controller: controller, input: input)
            if let failure = controller.failure {
                failureView(failure)
            }
        }
        .background(Theme.background)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text("Sheet music could not be shown")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .accessibilityIdentifier("sheet-failure")
    }
}

/// Hands the controller's web view to SwiftUI and tells the controller about every update.
private struct SheetWebView: UIViewRepresentable {
    let controller: SheetController
    let input: SheetInput

    func makeUIView(context: Context) -> WKWebView {
        controller.makeWebView()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        controller.apply(input)
    }
}

// MARK: - Controller

/// Owns the web view and everything said to the page and heard from it.
///
/// Order of events: the page loads and posts `ready`; the controller then calls `load` with the three
/// texts; when that answers, the page gets the current time and note colours. After that each update
/// sends only what changed: `setTime` when the step changes (or song time jumped), `setNoteStates`
/// when the sets change, `setOptions` when the finger switch changes.
@MainActor
@Observable
final class SheetController {
    /// Why the sheet cannot be shown; nil while it can.
    private(set) var failure: String?

    @ObservationIgnored private let files: SheetFiles
    @ObservationIgnored private let onSeek: @MainActor (Double) -> Void
    /// Told what a finger dragging the score does, step by step.
    @ObservationIgnored private let onScrub: @MainActor (SheetScrub) -> Void
    /// Told how loading the score ended: loaded, or failed (also when the page fails later).
    @ObservationIgnored private let onLoad: @MainActor (SheetLoadResult) -> Void
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var relay: SheetMessageRelay?
    @ObservationIgnored private var steps: SheetSteps?
    @ObservationIgnored private var startedLoading = false
    @ObservationIgnored private var isLoaded = false
    /// The newest thing the practice screen asked for.
    @ObservationIgnored private var latest: SheetInput?
    // What the page was last told.
    @ObservationIgnored private var sentFingers: Bool?
    @ObservationIgnored private var sentVisible = false
    @ObservationIgnored private var sentStep: Int?
    @ObservationIgnored private var sentJumps = 0
    @ObservationIgnored private var sentStates: SheetNoteStates?

    private static let log = Logger(subsystem: "app.pianolearning.ipad", category: "sheet")

    /// Calls `window.sheet.load` and answers with its result as JSON text. The three texts and the
    /// options arrive as arguments, never as part of this script.
    private static let loadScript = """
    try {
        const result = await window.sheet.load(musicXML, sheetJSON, songJSON, options);
        return JSON.stringify(result);
    } catch (error) {
        return JSON.stringify({ ok: false, error: String((error && error.message) || error) });
    }
    """

    init(
        files: SheetFiles,
        onSeek: @escaping @MainActor (Double) -> Void,
        onScrub: @escaping @MainActor (SheetScrub) -> Void = { _ in },
        onLoad: @escaping @MainActor (SheetLoadResult) -> Void = { _ in }
    ) {
        self.files = files
        self.onSeek = onSeek
        self.onScrub = onScrub
        self.onLoad = onLoad
    }

    // MARK: Web view

    /// The web view, made on first use. It shows only the bundled page, with read access to the
    /// `SheetWeb` folder and nothing else.
    func makeWebView() -> WKWebView {
        if let webView { return webView }

        let relay = SheetMessageRelay(controller: self)
        let content = WKUserContentController()
        content.add(relay, name: "sheet")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = relay
        view.accessibilityIdentifier = "sheet-view"
        // The page's own colour, so nothing white shows before the page has drawn.
        let background = UIColor(Theme.background)
        view.isOpaque = false
        view.backgroundColor = background
        view.underPageBackgroundColor = background
        // No bounce, no zoom, no scrolling by the user; taps still reach the page.
        let scroll = view.scrollView
        scroll.backgroundColor = background
        scroll.isScrollEnabled = false
        scroll.bounces = false
        scroll.bouncesZoom = false
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.pinchGestureRecognizer?.isEnabled = false

        self.webView = view
        self.relay = relay

        guard let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "SheetWeb") else {
            // Not changed here: this runs while SwiftUI is updating views.
            Task { [weak self] in self?.fail("SheetWeb/index.html is missing from the app.") }
            return view
        }
        view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return view
    }

    // MARK: From the page

    func handle(_ message: SheetMessage) {
        switch message {
        case .ready:
            loadScore()
        case let .error(text):
            Self.record("sheet error: \(text)")
        case let .seek(time):
            onSeek(time)
        }
    }

    func handle(_ scrub: SheetScrub) {
        onScrub(scrub)
    }

    /// Navigation or the web content process failed.
    func pageFailed(_ message: String) {
        fail(message)
    }

    /// Reads the three files and hands them to the page.
    private func loadScore() {
        guard !startedLoading, let webView else { return }
        startedLoading = true
        let musicXML: String
        let sheetJSON: String
        let songJSON: String
        do {
            musicXML = try String(contentsOf: files.musicXML, encoding: .utf8)
            sheetJSON = try String(contentsOf: files.sheetJSON, encoding: .utf8)
            songJSON = try String(contentsOf: files.songJSON, encoding: .utf8)
            steps = try SheetSteps(sheetJSON: Data(sheetJSON.utf8))
        } catch {
            fail(error.localizedDescription)
            return
        }
        let fingers = latest?.fingers ?? true
        sentFingers = fingers
        let arguments: [String: Any] = [
            "musicXML": musicXML,
            "sheetJSON": sheetJSON,
            "songJSON": songJSON,
            "options": ["fingerings": fingers],
        ]
        webView.callAsyncJavaScript(Self.loadScript, arguments: arguments, in: nil, in: .page) { [weak self] result in
            self?.loadFinished(result)
        }
    }

    private func loadFinished(_ result: Result<Any, any Error>) {
        let outcome: SheetLoadResult
        switch result {
        case let .success(value):
            outcome = SheetLoadResult.decode(value as? String)
        case let .failure(error):
            let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            outcome = .failure(detail ?? error.localizedDescription)
        }
        guard outcome.ok else {
            fail(outcome.error ?? "Unknown error")
            return
        }
        Self.record(outcome.logLine)
        isLoaded = true
        onLoad(outcome)
        flush(force: true)
    }

    private func fail(_ message: String) {
        failure = message
        let outcome = SheetLoadResult.failure(message)
        Self.record(outcome.logLine)
        onLoad(outcome)
    }

    // MARK: To the page

    /// Called on every update of the view (every frame while the sheet is shown).
    func apply(_ input: SheetInput) {
        latest = input
        flush(force: false)
    }

    /// Tells the page what changed since it was last told. `force` (and a view that was hidden
    /// until now) sends the time and the colours again.
    private func flush(force: Bool) {
        guard isLoaded, let steps, let input = latest else { return }

        if input.fingers != sentFingers {
            sentFingers = input.fingers
            call("window.sheet.setOptions({ fingerings: fingerings });", ["fingerings": input.fingers])
        }

        guard input.isVisible else {
            sentVisible = false
            return
        }
        let sendAll = force || !sentVisible
        sentVisible = true

        let step = steps.index(at: input.songTime)
        if sendAll || input.jumps != sentJumps || step != sentStep {
            sentStep = step
            sentJumps = input.jumps
            call("window.sheet.setTime(seconds);", ["seconds": input.songTime])
        }
        if sendAll || input.states != sentStates {
            sentStates = input.states
            let states: [String: [Int]] = ["hit": input.states.hit.sorted(), "missed": input.states.missed.sorted()]
            call("window.sheet.setNoteStates(states);", ["states": states])
        }
    }

    private func call(_ body: String, _ arguments: [String: Any]) {
        webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case let .failure(error) = result {
                let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                Self.record("sheet error: \(detail ?? error.localizedDescription)")
            }
        }
    }

    /// One line to the system log and, in a debug build, to standard output.
    private static func record(_ line: String) {
        log.info("\(line, privacy: .public)")
        #if DEBUG
        print("[PianoApp] \(line)")
        #endif
    }
}

// MARK: - Scrubbing

/// What the page posts while a finger drags the score: `{type: "scrub", phase: "begin"}`, then
/// `{type: "scrub", phase: "move", time}` while it moves and `{type: "scrub", phase: "end", time}` when it lifts.
/// `time` is the song time under the cursor position. (Read here, not in `SheetMessage.parse`.)
enum SheetScrub: Equatable {
    case begin
    case move(Double)
    case end(Double)

    /// The scrub step for what the page posted; nil for anything else, and for a `move` or `end`
    /// without a finite time.
    static func parse(_ body: Any) -> SheetScrub? {
        guard let fields = body as? [String: Any], fields["type"] as? String == "scrub",
              let phase = fields["phase"] as? String else { return nil }
        let time = (fields["time"] as? NSNumber)?.doubleValue
        switch phase {
        case "begin":
            return .begin
        case "move":
            guard let time, time.isFinite else { return nil }
            return .move(time)
        case "end":
            guard let time, time.isFinite else { return nil }
            return .end(time)
        default:
            return nil
        }
    }
}

// MARK: - Page callbacks

/// Receives the page's messages and the web view's navigation events for the controller.
/// The web view's message handler list keeps its handler alive, so this holds the controller only
/// weakly: the controller (and with it the web view) can go when the practice screen goes.
@MainActor
final class SheetMessageRelay: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private weak var controller: SheetController?

    init(controller: SheetController) {
        self.controller = controller
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let scrub = SheetScrub.parse(message.body) {
            controller?.handle(scrub)
            return
        }
        guard let parsed = SheetMessage.parse(message.body) else { return }
        controller?.handle(parsed)
    }

    /// Only the bundled page, a local file, may load.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.isFileURL == true ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        controller?.pageFailed(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        controller?.pageFailed(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.pageFailed("The web view's process ended.")
    }
}
