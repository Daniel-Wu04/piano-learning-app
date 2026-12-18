import CoreText
import Foundation
import OSLog

/// The fonts shipped inside the app (`Resources/Fonts`, Open Font License). They are registered
/// at launch, before any screen draws, so `Font.custom` finds them by PostScript name.
enum AppFonts {
    /// File names without the `.ttf`. Orbitron is one variable font holding all its weights.
    static let files = ["Orbitron", "Rajdhani-Medium", "Rajdhani-SemiBold", "Rajdhani-Bold"]

    private static let log = Logger(subsystem: "app.pianolearning.ipad", category: "fonts")

    static func register() {
        for name in files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else {
                log.error("font file missing: \(name, privacy: .public)")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                let reason = error?.takeRetainedValue().localizedDescription ?? "unknown"
                log.error("font not registered: \(name, privacy: .public): \(reason, privacy: .public)")
            }
        }
    }
}
