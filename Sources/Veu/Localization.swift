import AppKit
import Foundation

/// Veu's texts are written in English in the code; translations live in
/// Resources/<language>.lproj/Localizable.strings, keyed by the English text.
/// SwiftUI `Text("literal")` is translated automatically; every other text goes through `L`.
func L(_ english: String) -> String {
    Bundle.main.localizedString(forKey: english, value: english, table: nil)
}

/// `L` with values filled in: `Lf("Same keys as %@.", name)`.
func Lf(_ english: String, _ args: CVarArg...) -> String {
    String(format: L(english), arguments: args)
}

/// The language Veu's menus and windows use (separate from the language you dictate in).
enum AppLanguage {
    static let options: [(code: String, name: String)] = [("system", L("Same as the Mac")), ("en", "English"), ("ca", "Català")]

    /// "system", or a code saved for Veu alone.
    static var current: String {
        (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "local.veu.app")?["AppleLanguages"]
            as? [String])?.first ?? "system"
    }

    /// Takes effect the next time Veu opens.
    static func set(_ code: String) {
        if code == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        }
    }

    /// Quits and opens Veu again (a lecture in progress is finished from its saved audio).
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
