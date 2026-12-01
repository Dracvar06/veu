import CoreGraphics
import Foundation

/// A combination of modifier keys you hold (no letter key), e.g. Fn + Control.
struct KeyCombo: Codable, Hashable, Identifiable {
    var fn = false, control = false, option = false, shift = false, command = false
    var id: String { title }

    var title: String {
        var parts: [String] = []
        if fn { parts.append("Fn") }
        if control { parts.append("Control") }
        if option { parts.append("Option") }
        if shift { parts.append("Shift") }
        if command { parts.append("Command") }
        return parts.isEmpty ? L("Off") : parts.joined(separator: " + ")
    }

    var symbols: String {
        var s = ""
        if fn { s += "fn " }
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        return s.trimmingCharacters(in: .whitespaces)
    }

    var isOff: Bool { !(fn || control || option || shift || command) }

    /// True when exactly these keys are held.
    func matches(_ flags: CGEventFlags) -> Bool {
        !isOff
            && flags.contains(.maskSecondaryFn) == fn
            && flags.contains(.maskControl) == control
            && flags.contains(.maskAlternate) == option
            && flags.contains(.maskShift) == shift
            && flags.contains(.maskCommand) == command
    }

    static let off = KeyCombo()

    /// The choices offered in Settings.
    static let presets: [KeyCombo] = [
        KeyCombo(fn: true, control: true),
        KeyCombo(fn: true, option: true),
        KeyCombo(fn: true, shift: true),
        KeyCombo(fn: true, command: true),
        KeyCombo(control: true, option: true),
        KeyCombo(control: true, shift: true),
        KeyCombo(option: true, shift: true),
        KeyCombo(control: true, option: true, command: true),
        KeyCombo(fn: true),
        .off,
    ]
}

/// The things you can do with the keyboard.
enum Action: String, CaseIterable, Identifiable, Codable {
    case dictate, handsFree, command, ask, lecture
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictate: return L("Dictate (hold)")
        case .handsFree: return L("Hands-free (press to start, press to stop)")
        case .command: return L("Command mode (hold)")
        case .ask: return L("Ask Veu (hold)")
        case .lecture: return L("Lecture (press to start, press to stop)")
        }
    }

    /// Press once to start, again to stop (instead of holding).
    var isToggle: Bool { self == .handsFree || self == .lecture }

    var help: String {
        switch self {
        case .dictate: return L("Hold the keys, speak, let go. The text appears where your cursor is.")
        case .handsFree: return L("Press once to start and once to stop. Pause and Stop buttons appear in the notch.")
        case .command: return L("Select text, hold the keys and say what to do (\"make it shorter\", \"tradueix-ho a l'anglès\"). With nothing selected, it writes what you ask for. Needs AI cleanup.")
        case .ask: return L("Hold the keys and ask a question, or select text and say what to do with it (\"tradueix-ho al català\"). The answer appears in the notch. Uses the bigger model in Settings › AI.")
        case .lecture: return L("Records a whole class and saves a transcript with timestamps (Settings › Lectures). You can also start it from the menu-bar icon.")
        }
    }

    var defaultCombo: KeyCombo {
        switch self {
        case .dictate: return KeyCombo(fn: true, control: true)
        case .handsFree: return KeyCombo(fn: true, shift: true)
        case .command: return KeyCombo(fn: true, option: true)
        case .ask: return KeyCombo(fn: true, command: true)
        case .lecture: return .off
        }
    }
}
