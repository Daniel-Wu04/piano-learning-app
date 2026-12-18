import OSLog
import SwiftUI

@main
struct PianoAppApp: App {
    @State private var entries = SongLibrary.loadBundled()
    /// The piano over USB, made once at launch and shared with every screen.
    @State private var piano = PianoConnection(verbose: LaunchOptions.current.midilog, log: PianoAppApp.logMIDI)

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
                .preferredColorScheme(.dark)
        }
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
