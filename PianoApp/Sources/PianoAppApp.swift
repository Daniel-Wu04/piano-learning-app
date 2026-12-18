import OSLog
import SwiftUI

@main
struct PianoAppApp: App {
    @State private var entries = SongLibrary.loadBundled()
    /// The piano over USB, made once at launch and shared with every screen.
    @State private var piano = PianoConnection(verbose: LaunchOptions.current.midilog, log: PianoAppApp.logMIDI)
    /// The microphone, made at most once at launch and shared with every screen; nil when this
    /// launch has none (`makeMicrophone`).
    @State private var microphone = PianoAppApp.makeMicrophone(LaunchOptions.current)

    init() {
        // The bundled fonts, before any screen draws text.
        AppFonts.register()
        // `-uitest -resetprefs`: the UI tests start from no saved choices. Done before any screen
        // reads them.
        let options = LaunchOptions.current
        if options.uitest, options.resetPrefs, let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
    }

    var body: some Scene {
        WindowGroup {
            SongListView(entries: entries, options: LaunchOptions.current)
                .environment(piano)
                .environment(microphone)
                .preferredColorScheme(.dark)
        }
    }

    /// `-mic test` makes none (the test microphone needs no audio), and neither does `-uitest`
    /// without `-mic on` (the permission question would block the tap tests). Otherwise one.
    private static func makeMicrophone(_ options: LaunchOptions) -> MicInput? {
        if options.micTest { return nil }
        if options.uitest && options.mic != true { return nil }
        return MicInput(verbose: options.miclog)
    }

    private static let midiLog = Logger(subsystem: "app.pianolearning.ipad", category: "midi")

    /// The connection's log lines go to the system log (`-midilog` adds one per key and note).
    private static func logMIDI(_ line: String, isError: Bool) {
        if isError {
            midiLog.error("\(line, privacy: .public)")
        } else {
            midiLog.info("\(line, privacy: .public)")
        }
    }
}
