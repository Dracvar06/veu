import AppKit
import Foundation
import ServiceManagement

/// How Veu should write in a given app.
enum WritingStyle: String, Codable, CaseIterable, Identifiable {
    case casual, proper, tidy, exact
    var id: String { rawValue }

    var title: String {
        switch self {
        case .casual: return L("Casual")
        case .proper: return L("Proper")
        case .tidy: return L("Tidy")
        case .exact: return L("Exact")
        }
    }

    var explanation: String {
        switch self {
        case .casual: return L("Like a chat message: light punctuation, no full stop at the end.")
        case .proper: return L("Full sentences and proper punctuation, for email and documents.")
        case .tidy: return L("Fixes punctuation, ums and false starts; keeps your words.")
        case .exact: return L("Exactly what you said, no AI. Best for code and Terminal.")
        }
    }
}

/// One word Veu should spell right, and what Whisper sometimes writes instead.
struct WordEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var word: String
    /// Comma-separated wrong spellings, e.g. "Clàudia, Cloud".
    var heardAs: String = ""

    var variants: [String] {
        heardAs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// What happens to sound playing on the Mac's speakers while you dictate.
enum SpeakerMode: String, CaseIterable, Identifiable {
    case keepPlaying, mute, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keepPlaying: return L("Keep playing, and remove it from what Veu hears (experimental)")
        case .mute: return L("Mute the speakers while you dictate")
        case .off: return L("Do nothing")
        }
    }
}

enum IndicatorPlacement: String, CaseIterable, Identifiable {
    case automatic, pill
    var id: String { rawValue }
    var title: String { self == .automatic ? L("In the notch (pill on other screens)") : L("Always a pill under the menu bar") }
}

/// One past dictation, for the Recent menu.
struct HistoryItem: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let text: String
}

/// Every setting, saved automatically. The Settings window edits these directly.
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    // Keys
    @Published var shortcuts: [Action: KeyCombo] { didSet { save(shortcuts.mapKeys(\.rawValue), "shortcuts") } }

    // Language
    /// "auto" or a language code that is always used.
    @Published var language: String { didSet { d.set(language, forKey: "language") } }
    /// The languages "auto" may choose between.
    @Published var autoLanguages: [String] { didSet { d.set(autoLanguages, forKey: "autoLanguages") } }

    // Writing
    @Published var aiModel: String { didSet { d.set(aiModel, forKey: "aiModel") } }
    @Published var styles: [String: WritingStyle] { didSet { save(styles, "styles") } }
    @Published var defaultStyle: WritingStyle { didSet { d.set(defaultStyle.rawValue, forKey: "defaultStyle") } }
    @Published var removeFillers: Bool { didSet { d.set(removeFillers, forKey: "removeFillers") } }
    @Published var smartSpace: Bool { didSet { d.set(smartSpace, forKey: "smartSpace") } }
    /// Emails: greeting and sign-off on their own lines.
    @Published var letterLayout: Bool { didSet { d.set(letterLayout, forKey: "letterLayout") } }
    @Published var words: [WordEntry] { didSet { saveWords() } }

    // Look and feel
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    /// Show the words in the notch while you speak.
    @Published var livePreview: Bool { didSet { d.set(livePreview, forKey: "livePreview") } }
    /// Sound on the Mac's speakers while dictating (headphones are never touched).
    @Published var speakerMode: SpeakerMode { didSet { d.set(speakerMode.rawValue, forKey: "speakerMode") } }
    /// Keep playing: echo cancellation stays set up (~70 MB) instead of only while sound plays.
    @Published var echoAlwaysReady: Bool { didSet { d.set(echoAlwaysReady, forKey: "echoAlwaysReady") } }
    @Published var placement: IndicatorPlacement { didSet { d.set(placement.rawValue, forKey: "placement") } }

    // Memory
    /// Minutes of no dictation before the speech model is freed. 0 = keep it loaded.
    @Published var idleMinutes: Int { didSet { d.set(idleMinutes, forKey: "idleMinutes") } }

    // History (the last 10 dictations, kept only on this Mac)
    @Published var keepHistory: Bool {
        didSet {
            d.set(keepHistory, forKey: "keepHistory")
            if !keepHistory { clearHistory() }
        }
    }
    @Published private(set) var history: [HistoryItem] = []
    static let historyLimit = 10
    private static var historyURL: URL { Settings.supportDir.appendingPathComponent("history.json") }

    func addHistory(_ text: String) {
        guard keepHistory, !text.isEmpty else { return }
        history.insert(HistoryItem(date: Date(), text: text), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: Self.historyURL, options: .atomic) }
    }

    func clearHistory() {
        history = []
        try? FileManager.default.removeItem(at: Self.historyURL)
    }

    // Lectures
    @Published var lectureFolder: String { didSet { d.set(lectureFolder, forKey: "lectureFolder") } }
    @Published var keepLectureAudio: Bool { didSet { d.set(keepLectureAudio, forKey: "keepLectureAudio") } }

    static var defaultLectureFolder: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Veu Lectures").path
    }
    var lectureFolderURL: URL { URL(fileURLWithPath: lectureFolder, isDirectory: true) }

    /// Apps that get a style unless you change it. Bundle id -> style.
    static let builtInStyles: [String: WritingStyle] = [
        // Chats
        "net.whatsapp.WhatsApp": .casual, "ru.keepcoder.Telegram": .casual, "org.telegram.desktop": .casual,
        "com.tencent.xinWeChat": .casual, "com.apple.MobileSMS": .casual, "com.tinyspeck.slackmacgap": .casual,
        "com.hnc.Discord": .casual,
        // Email and documents
        "com.apple.mail": .proper, "com.apple.iWork.Pages": .proper, "com.apple.iWork.Keynote": .proper,
        "com.microsoft.Word": .proper, "com.microsoft.Outlook": .proper, "md.obsidian": .proper,
        "com.apple.Notes": .proper,
        // Code and terminals
        "com.apple.Terminal": .exact, "com.googlecode.iterm2": .exact, "com.microsoft.VSCode": .exact,
        "com.apple.dt.Xcode": .exact, "com.jetbrains.pycharm": .exact, "com.jetbrains.WebStorm": .exact,
        "com.jetbrains.datagrip": .exact, "com.google.android.studio": .exact, "com.google.antigravity": .exact,
        "dev.zed.Zed": .exact, "com.mitchellh.ghostty": .exact, "dev.warp.Warp-Stable": .exact,
        "cc.arduino.IDE2": .exact,
    ]

    private init() {
        let d = UserDefaults.standard
        let savedKeys: [String: KeyCombo] = Self.load("shortcuts") ?? [:]
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.map { a in (a, savedKeys[a.rawValue] ?? a.defaultCombo) })
        language = d.string(forKey: "language") ?? "auto"
        autoLanguages = d.stringArray(forKey: "autoLanguages") ?? Self.defaultAutoLanguages()
        aiModel = d.string(forKey: "aiModel") ?? ""
        styles = Self.load("styles") ?? Self.builtInStyles
        defaultStyle = WritingStyle(rawValue: d.string(forKey: "defaultStyle") ?? "") ?? .tidy
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? true
        smartSpace = d.object(forKey: "smartSpace") as? Bool ?? true
        letterLayout = d.object(forKey: "letterLayout") as? Bool ?? true
        sounds = d.object(forKey: "sounds") as? Bool ?? true
        livePreview = d.object(forKey: "livePreview") as? Bool ?? true
        speakerMode = SpeakerMode(rawValue: d.string(forKey: "speakerMode") ?? "")
            ?? ((d.object(forKey: "muteSpeakers") as? Bool) == false ? .off : .mute)
        echoAlwaysReady = d.object(forKey: "echoAlwaysReady") as? Bool ?? true
        placement = IndicatorPlacement(rawValue: d.string(forKey: "placement") ?? "") ?? .automatic
        idleMinutes = d.object(forKey: "idleMinutes") as? Int ?? 10
        lectureFolder = d.string(forKey: "lectureFolder") ?? Self.defaultLectureFolder
        keepLectureAudio = d.object(forKey: "keepLectureAudio") as? Bool ?? true
        words = Self.loadWords()
        keepHistory = d.object(forKey: "keepHistory") as? Bool ?? true
        if let data = try? Data(contentsOf: Self.historyURL),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data) { history = saved }
    }

    /// Your Mac's languages (that Whisper knows), plus English.
    static func defaultAutoLanguages() -> [String] {
        var codes: [String] = []
        for id in Locale.preferredLanguages {
            let code = String(id.prefix(while: { $0 != "-" && $0 != "_" }))
            if Languages.all.contains(where: { $0.code == code }), !codes.contains(code) { codes.append(code) }
        }
        if !codes.contains("en") { codes.append("en") }
        return codes
    }

    /// Web mail in a browser tab gets the email style unless you chose a style for that browser.
    static let webMailTitles = ["Gmail", "Outlook", "Proton Mail", "Yahoo Mail", "iCloud Mail", "Fastmail"]

    func style(for bundleID: String?, title: String? = nil) -> WritingStyle {
        if let bundleID, let chosen = styles[bundleID] { return chosen }
        if let title, Self.webMailTitles.contains(where: { title.contains($0) }) { return .proper }
        return defaultStyle
    }

    /// The prompt that nudges Whisper towards the right spellings.
    var whisperPrompt: String {
        words.map(\.word).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Replaces known wrong spellings ("Clàudia" -> "Claude"), whole words only, any case.
    func applyFixes(_ text: String) -> String {
        var out = text
        for entry in words where !entry.word.isEmpty {
            for variant in entry.variants {
                let pattern = #"(?i)(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: variant) + #"(?![\p{L}\p{N}])"#
                out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: entry.word),
                                               options: .regularExpression)
            }
        }
        return out
    }

    func resetAll() {
        for key in ["shortcuts", "language", "autoLanguages", "aiModel", "styles", "defaultStyle", "removeFillers",
                    "smartSpace", "letterLayout", "sounds", "livePreview", "speakerMode", "echoAlwaysReady", "muteSpeakers", "placement", "idleMinutes", "lectureFolder",
                    "keepLectureAudio"] {
            d.removeObject(forKey: key)
        }
        lectureFolder = Self.defaultLectureFolder
        keepLectureAudio = true
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0, $0.defaultCombo) })
        language = "auto"
        autoLanguages = Self.defaultAutoLanguages()
        aiModel = ""
        styles = Self.builtInStyles
        defaultStyle = .tidy
        removeFillers = true
        smartSpace = true
        letterLayout = true
        sounds = true
        livePreview = true
        speakerMode = .mute
        echoAlwaysReady = true
        placement = .automatic
        idleMinutes = 10
    }

    // MARK: Open at login (macOS keeps this one itself)

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.write("login item change failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Saving

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static var wordsURL: URL { Settings.supportDir.appendingPathComponent("words.json") }

    private static func loadWords() -> [WordEntry] {
        if let data = try? Data(contentsOf: wordsURL),
           let list = try? JSONDecoder().decode([WordEntry].self, from: data) {
            return list
        }
        // First run: start from the old words.txt list if there is one.
        return Settings.legacyWords.map { WordEntry(word: $0) }
    }

    private func saveWords() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(words).write(to: Self.wordsURL, options: .atomic)
    }
}

extension Dictionary {
    func mapKeys<K: Hashable>(_ f: (Key) -> K) -> [K: Value] {
        Dictionary<K, Value>(uniqueKeysWithValues: map { (f($0.key), $0.value) })
    }
}

/// Info about an app for the Styles list.
struct AppInfo: Identifiable {
    let id: String  // bundle id
    let name: String
    let icon: NSImage

    static func lookup(_ bundleID: String) -> AppInfo? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return AppInfo(id: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}

/// Languages Whisper handles well, with their own names.
enum Languages {
    static let all: [(code: String, name: String)] = [
        ("ca", "Català"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
        ("it", "Italiano"), ("pt", "Português"), ("nl", "Nederlands"), ("eu", "Euskara"), ("gl", "Galego"),
        ("pl", "Polski"), ("sv", "Svenska"), ("da", "Dansk"), ("no", "Norsk"), ("fi", "Suomi"),
        ("cs", "Čeština"), ("ro", "Română"), ("hu", "Magyar"), ("el", "Ελληνικά"), ("tr", "Türkçe"),
        ("ru", "Русский"), ("uk", "Українська"), ("ar", "العربية"), ("he", "עברית"), ("hi", "हिन्दी"),
        ("zh", "中文"), ("ja", "日本語"), ("ko", "한국어"), ("vi", "Tiếng Việt"), ("id", "Bahasa Indonesia"),
    ]

    static func name(_ code: String) -> String { all.first { $0.code == code }?.name ?? code }
}
