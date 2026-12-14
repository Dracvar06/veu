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
        case .casual: return L("Everything Tidy does, written like a chat message: lighter punctuation and no full stop at the end.")
        case .proper: return L("Everything Tidy does, with full sentences and proper punctuation, for email and documents.")
        case .tidy: return L("Removes ums, false starts and repeated words, tries to fix misheard words, and fixes punctuation. Keeps your words.")
        case .exact: return L("What you said, without ums and stutters, no AI. Best for code and Terminal.")
        }
    }
}

/// One word Veu should spell right, and what Whisper sometimes writes instead.
struct WordEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var word: String
    /// Comma-separated wrong spellings, e.g. "Clàudia, Cloud".
    var heardAs: String = ""
    /// Replace even when Whisper was sure of what it heard. Off: only when it was unsure, so
    /// a real "Clàudia" (said clearly) isn't changed into "Claude".
    var always = false

    init(word: String, heardAs: String = "", always: Bool = false) {
        self.word = word
        self.heardAs = heardAs
        self.always = always
    }

    init(from decoder: Decoder) throws {  // older words.json files have no "always"
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        word = try c.decode(String.self, forKey: .word)
        heardAs = try c.decodeIfPresent(String.self, forKey: .heardAs) ?? ""
        always = try c.decodeIfPresent(Bool.self, forKey: .always) ?? false
    }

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
    /// What the key with a microphone on it (F5) does (an Action), or "" to leave it to macOS.
    @Published var micKey: String { didSet { d.set(micKey, forKey: "micKey") } }
    @Published var shortcuts: [Action: KeyCombo] { didSet { save(shortcuts.mapKeys(\.rawValue), "shortcuts") } }

    // Language
    /// "auto" or a language code that is always used.
    @Published var language: String { didSet { d.set(language, forKey: "language") } }
    /// The languages "auto" may choose between.
    @Published var autoLanguages: [String] { didSet { d.set(autoLanguages, forKey: "autoLanguages") } }
    /// How much more each language counts when Whisper hesitates (language code -> 1.5, 2, 3...).
    /// Missing = 1. Helps languages Whisper under-hears, like Catalan next to Spanish.
    @Published var languageBoosts: [String: Double] { didSet { d.set(languageBoosts, forKey: "languageBoosts") } }

    // Writing
    @Published var aiModel: String { didSet { d.set(aiModel, forKey: "aiModel") } }
    /// The bigger model on this Mac for Ask Veu ("" = use the small one).
    @Published var askModel: String { didSet { d.set(askModel, forKey: "askModel") } }
    /// Ask Veu answers with GLM online (OnlineAI); `askModel` then only steps in when that fails.
    @Published var askOnline: Bool { didSet { if !drawingOnly { d.set(askOnline, forKey: "askOnline") } } }
    /// GLM online may ask for a picture of the screen when a question needs it.
    @Published var askSeesScreen: Bool { didSet { d.set(askSeesScreen, forKey: "askSeesScreen") } }
    /// Your own assistant (AskTools): whether GLM may ask it, its address and what you call it.
    @Published var askAssistant: Bool { didSet { d.set(askAssistant, forKey: "askAssistant") } }
    @Published var assistantURL: String { didSet { d.set(assistantURL, forKey: "assistantURL") } }
    @Published var assistantName: String { didSet { d.set(assistantName, forKey: "assistantName") } }
    /// Ask Veu (online) may set alarms and open apps on this Mac.
    @Published var askActs: Bool { didSet { d.set(askActs, forKey: "askActs") } }
    /// Your assistant may set alarms that ring on this Mac (and hears about the ones set here).
    @Published var assistantAlarms: Bool { didSet { d.set(assistantAlarms, forKey: "assistantAlarms"); AssistantAlarms.shared.update() } }
    var assistant: Assistant? { askAssistant ? Assistant(name: assistantName, address: assistantURL) : nil }
    /// A model server on this Mac that answers when GLM online can't (LocalServer). No setting in the window: set with
    /// `defaults write local.veu.app askServer http://127.0.0.1:PORT` and `askServerModel NAME`. Off by default.
    var askServer: LocalServer? { LocalServer(address: d.string(forKey: "askServer") ?? "", model: d.string(forKey: "askServerModel") ?? "") }
    /// "Make it shorter" changes the selected text at once (off: shows it in the card first).
    @Published var askReplaces: Bool { didSet { d.set(askReplaces, forKey: "askReplaces") } }
    @Published var keepConversations: Bool { didSet { d.set(keepConversations, forKey: "keepConversations") } }
    @Published var styles: [String: WritingStyle] { didSet { save(styles, "styles") } }
    @Published var defaultStyle: WritingStyle { didSet { d.set(defaultStyle.rawValue, forKey: "defaultStyle") } }
    @Published var removeFillers: Bool { didSet { d.set(removeFillers, forKey: "removeFillers") } }
    @Published var smartSpace: Bool { didSet { d.set(smartSpace, forKey: "smartSpace") } }
    /// Emails: greeting and sign-off on their own lines.
    @Published var letterLayout: Bool { didSet { d.set(letterLayout, forKey: "letterLayout") } }
    @Published var words: [WordEntry] { didSet { saveWords() } }
    /// Suggest adding a word when you correct one in a dictation.
    @Published var learnCorrections: Bool { didSet { d.set(learnCorrections, forKey: "learnCorrections") } }

    // Look and feel
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    /// Show the words in the notch while you speak.
    @Published var livePreview: Bool { didSet { d.set(livePreview, forKey: "livePreview") } }
    /// Sound on the Mac's speakers while dictating (headphones are never touched).
    @Published var speakerMode: SpeakerMode { didSet { d.set(speakerMode.rawValue, forKey: "speakerMode") } }
    /// Keep playing: echo cancellation stays set up (~70 MB) instead of only while sound plays.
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
    /// After a lecture, work out who spoke when (Speakers).
    @Published var lectureSpeakers: Bool { didSet { d.set(lectureSpeakers, forKey: "lectureSpeakers") } }
    /// Recordings from the phone (PhoneInbox), and the code the phone has to know.
    @Published var phoneInbox: Bool { didSet { d.set(phoneInbox, forKey: "phoneInbox") } }
    @Published var phoneCode: String { didSet { d.set(phoneCode, forKey: "phoneCode") } }
    @Published var keepLectureAudio: Bool { didSet { d.set(keepLectureAudio, forKey: "keepLectureAudio") } }
    /// Starting a lecture again within this many minutes of stopping adds it to the last one (0 = never).
    @Published var lectureContinueMinutes: Int { didSet { d.set(lectureContinueMinutes, forKey: "lectureContinueMinutes") } }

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
        micKey = d.string(forKey: "micKey") ?? ""
        let savedKeys: [String: KeyCombo] = Self.load("shortcuts") ?? [:]
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.map { a in (a, savedKeys[a.rawValue] ?? a.defaultCombo) })
        language = d.string(forKey: "language") ?? "auto"
        autoLanguages = d.stringArray(forKey: "autoLanguages") ?? Self.defaultAutoLanguages()
        if let saved = d.dictionary(forKey: "languageBoosts") as? [String: Double] {
            languageBoosts = saved
        } else if let main = d.string(forKey: "mainLanguage"), !main.isEmpty {  // 0.8.2–0.8.3: one main language
            let migrated = [main: d.object(forKey: "mainLanguageBoost") as? Double ?? 3]
            d.set(migrated, forKey: "languageBoosts")  // Whisper reads it from here
            languageBoosts = migrated
        } else {
            languageBoosts = [:]
        }
        aiModel = d.string(forKey: "aiModel") ?? ""
        askModel = d.string(forKey: "askModel") ?? Ollama.askRecommended
        askOnline = d.bool(forKey: "askOnline")
        askSeesScreen = d.bool(forKey: "askSeesScreen")
        askAssistant = d.bool(forKey: "askAssistant")
        askActs = d.bool(forKey: "askActs")
        assistantAlarms = d.bool(forKey: "assistantAlarms")
        assistantURL = d.string(forKey: "assistantURL") ?? ""
        assistantName = d.string(forKey: "assistantName") ?? ""
        askReplaces = d.object(forKey: "askReplaces") as? Bool ?? true
        keepConversations = d.object(forKey: "keepConversations") as? Bool ?? true
        styles = Self.load("styles") ?? Self.builtInStyles
        defaultStyle = WritingStyle(rawValue: d.string(forKey: "defaultStyle") ?? "") ?? .tidy
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? true
        smartSpace = d.object(forKey: "smartSpace") as? Bool ?? true
        letterLayout = d.object(forKey: "letterLayout") as? Bool ?? true
        sounds = d.object(forKey: "sounds") as? Bool ?? true
        livePreview = d.object(forKey: "livePreview") as? Bool ?? true
        speakerMode = SpeakerMode(rawValue: d.string(forKey: "speakerMode") ?? "")
            ?? ((d.object(forKey: "muteSpeakers") as? Bool) == false ? .off : .mute)
        placement = IndicatorPlacement(rawValue: d.string(forKey: "placement") ?? "") ?? .automatic
        idleMinutes = d.object(forKey: "idleMinutes") as? Int ?? 10
        lectureFolder = d.string(forKey: "lectureFolder") ?? Self.defaultLectureFolder
        phoneInbox = d.bool(forKey: "phoneInbox")
        phoneCode = d.string(forKey: "phoneCode") ?? ""
        lectureSpeakers = d.bool(forKey: "lectureSpeakers")
        keepLectureAudio = d.object(forKey: "keepLectureAudio") as? Bool ?? true
        lectureContinueMinutes = d.object(forKey: "lectureContinueMinutes") as? Int ?? 5
        words = Self.loadWords()
        learnCorrections = d.object(forKey: "learnCorrections") as? Bool ?? true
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

    /// What we know about how sure Whisper was when fixing spellings.
    enum FixMode {
        /// Nothing known (lectures, tests): every fix.
        case all
        /// "Only when unsure" fixes are applied where Whisper's confidence was below `unsure`.
        case confidence([Whisper.WordConfidence])
        /// Second pass (after the AI): only the "always" fixes, the others were decided already.
        case alwaysOnly
    }
    static let unsure: Float = 0.9

    /// Replaces known wrong spellings ("Clàudia" -> "Claude"), whole words only, any case.
    func applyFixes(_ text: String, _ mode: FixMode = .all, entries: [WordEntry]? = nil) -> String {
        var out = text
        if case .alwaysOnly = mode {} else { out = Self.fixCodes(out, entries: entries ?? words) }
        for entry in entries ?? words where !entry.word.isEmpty {
            for variant in entry.variants {
                let pattern = #"(?i)(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: variant) + #"(?![\p{L}\p{N}])"#
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                var sure: [Bool] = []  // per occurrence, in order: was Whisper sure of it?
                switch mode {
                case .all: break
                case .alwaysOnly: if !entry.always { continue }
                case .confidence(let heard): if !entry.always { sure = Self.sureness(of: variant, in: heard) }
                }
                let ns = out as NSString
                var result = ""
                var last = 0
                for (k, m) in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)).enumerated() {
                    result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    let keep = !sure.isEmpty && (k < sure.count ? sure[k] : sure.allSatisfy { $0 })
                    result += keep ? ns.substring(with: m.range) : entry.word
                    last = m.range.location + m.range.length
                }
                result += ns.substring(from: last)
                out = result
            }
        }
        return out
    }

    /// Codes in your words like "119A" or "20AL": Whisper writes "one nineteen A" as "1.19a", "1.19 A" or
    /// "119 a". Those become the code, except after "problem" ("problem 1.19a" is a real problem number).
    static func fixCodes(_ text: String, entries: [WordEntry]) -> String {
        let codes = Set(entries.flatMap { entry in
            entry.word.split(separator: " ").map(String.init).filter { $0.range(of: #"^\d+[A-Za-z]+$"#, options: .regularExpression) != nil }
        })
        var out = text
        // With "PHYS" in the hint, Whisper sometimes writes "physics" as "PHYSICS": a longer word in capitals that
        // starts with one of your words in capitals gets normal capitals back.
        let caps = Set(entries.flatMap { $0.word.split(separator: " ").map(String.init) }
            .filter { $0.count >= 3 && $0.allSatisfy { $0.isUppercase } })
        for word in caps {
            guard let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: word) + #"\p{Lu}+(?![\p{L}\p{N}])"#) else { continue }
            for m in regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let r = Range(m.range, in: out) else { continue }
                out.replaceSubrange(r, with: out[r].prefix(1) + out[r].dropFirst().lowercased())
            }
        }
        for code in codes {
            guard let split = code.firstIndex(where: \.isLetter) else { continue }
            let digits = code[..<split].map { String($0) }, letters = String(code[split...])
            guard digits.count >= 2 else { continue }
            let before = #"(?<!problem |problema |Problem |Problema |exercise |exercici |ex\. |p\. )(?<![\p{L}\p{N}.])"#
            let after = #"(?![\p{L}\p{N}])"#
            // "1.19a", "1.19 A": a dot inside the number, so any case ("1.19a" is never Catalan).
            let dotted = (1..<digits.count).map { k in
                digits[..<k].joined() + #"\."# + digits[k...].joined()
            }.joined(separator: "|")
            let loose = before + "(?:" + dotted + #")[\s.-]?(?i:"# + NSRegularExpression.escapedPattern(for: letters) + ")" + after
            // "119 A", "20 AL": only with the capitals as in the code ("del 20 al 30" stays).
            let spaced = before + digits.joined() + #"[\s-]"# + NSRegularExpression.escapedPattern(for: letters) + after
            for pattern in [loose, spaced] {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: code)
            }
        }
        return out
    }

    /// For each time `variant` appears in what Whisper heard: true if it was sure of it.
    private static func sureness(of variant: String, in heard: [Whisper.WordConfidence]) -> [Bool] {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let target = variant.split(separator: " ").map { norm(String($0)) }
        guard !target.isEmpty, heard.count >= target.count else { return [] }
        var out: [Bool] = []
        var i = 0
        while i + target.count <= heard.count {
            let piece = heard[i..<(i + target.count)]
            if piece.map({ norm($0.word) }) == target {
                out.append(piece.allSatisfy { $0.p >= unsure })
                i += target.count
            } else {
                i += 1
            }
        }
        return out
    }

    /// Adds a fix learned from your correction ("only when unsure").
    func learn(word: String, heardAs: String) {
        if let i = words.firstIndex(where: { $0.word == word }) {
            let list = words[i].variants + [heardAs]
            words[i].heardAs = list.joined(separator: ", ")
        } else {
            words.append(WordEntry(word: word, heardAs: heardAs))
        }
    }

    /// For drawing settings offscreen in a test run. Nothing is saved: run from Veu.app, these are your real settings.
    func renderOnly(online: Bool) {
        drawingOnly = true
        askOnline = online
    }
    private var drawingOnly = false

    func resetAll() {
        for key in ["shortcuts", "micKey", "language", "autoLanguages", "languageBoosts", "mainLanguage", "mainLanguageBoost", "aiModel", "styles", "defaultStyle", "removeFillers",
                    "smartSpace", "letterLayout", "sounds", "livePreview", "speakerMode", "muteSpeakers", "placement", "idleMinutes", "lectureFolder",
                    "keepLectureAudio", "phoneInbox", "phoneCode", "lectureSpeakers", "lectureContinueMinutes", "askModel", "askOnline", "askSeesScreen", "askAssistant", "askActs", "assistantAlarms", "assistantURL", "assistantName", "askReplaces", "keepConversations"] {
            d.removeObject(forKey: key)
        }
        lectureFolder = Self.defaultLectureFolder
        keepLectureAudio = true
        lectureSpeakers = false
        phoneInbox = false
        phoneCode = ""
        lectureContinueMinutes = 5
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0, $0.defaultCombo) })
        micKey = ""
        language = "auto"
        autoLanguages = Self.defaultAutoLanguages()
        languageBoosts = [:]
        aiModel = ""
        askModel = Ollama.askRecommended
        askOnline = false
        askSeesScreen = false
        askAssistant = false
        askActs = false
        assistantAlarms = false
        assistantURL = ""
        assistantName = ""
        askReplaces = true
        keepConversations = true
        styles = Self.builtInStyles
        defaultStyle = .tidy
        removeFillers = true
        smartSpace = true
        letterLayout = true
        sounds = true
        livePreview = true
        speakerMode = .mute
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
