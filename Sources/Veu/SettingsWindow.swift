import AppKit
import AVFoundation
import SwiftUI

/// Opens (or brings forward) the Settings window.
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    let state = SettingsState()

    func show(tab: SettingsTab? = nil) {
        if let tab { state.tab = tab }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = L("Veu Settings")
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(prefs: .shared, state: state))
            w.center()
            window = w
        }
        state.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case setup, general, keys, languages, writing, words, lectures, ai, conversations
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: return L("Setup")
        case .general: return L("General")
        case .keys: return L("Keys")
        case .languages: return L("Languages")
        case .writing: return L("Writing")
        case .words: return L("Words")
        case .lectures: return L("Lectures")
        case .ai: return L("AI")
        case .conversations: return L("Conversations")
        }
    }
    var symbol: String {
        switch self {
        case .setup: return "checklist"
        case .general: return "gearshape"
        case .keys: return "keyboard"
        case .languages: return "globe"
        case .writing: return "text.alignleft"
        case .words: return "character.book.closed"
        case .lectures: return "graduationcap"
        case .ai: return "sparkles"
        case .conversations: return "bubble.left.and.bubble.right"
        }
    }
}

/// Things the window shows that aren't settings (permissions, models, last dictation).
final class SettingsState: ObservableObject {
    @Published var tab: SettingsTab = .general
    @Published var accessibility = false
    @Published var microphone = AVAuthorizationStatus.notDetermined
    @Published var modelReady = false
    @Published var downloadProgress: Double?
    @Published var downloadError: String?
    @Published var ollamaModels: [Ollama.Model] = []
    @Published var ollamaRunning = false
    @Published var lastDictation = ""

    var allReady: Bool { accessibility && microphone == .authorized && modelReady }
    var onDownloadModel: () -> Void = {}
    /// The lecture being transcribed again, and how to start one.
    @Published var redoing: URL?
    var onTranscribeAgain: (URL) -> Void = { _ in }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        modelReady = FileManager.default.fileExists(atPath: Settings.modelURL.path)
        DispatchQueue.global().async {
            let models = Ollama.models()
            let running = Ollama.isRunning()
            DispatchQueue.main.async {
                self.ollamaModels = models
                self.ollamaRunning = running
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: SettingsState

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: Binding(get: { state.tab }, set: { if let t = $0 { state.tab = t } })) { tab in
                Label {
                    HStack {
                        Text(tab.title)
                        if tab == .setup, !state.allReady {
                            Spacer()
                            Circle().fill(Color.orange).frame(width: 7, height: 7)
                        }
                    }
                } icon: { Image(systemName: tab.symbol) }
                .tag(tab)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch state.tab {
                    case .setup: SetupPane(state: state)
                    case .general: GeneralPane(prefs: prefs)
                    case .keys: KeysPane(prefs: prefs)
                    case .languages: LanguagesPane(prefs: prefs)
                    case .writing: WritingPane(prefs: prefs)
                    case .words: WordsPane(prefs: prefs, state: state)
                    case .lectures: LecturesPane(prefs: prefs, state: state)
                    case .ai: AIPane(prefs: prefs, state: state)
                    case .conversations: ConversationsPane(prefs: prefs, store: .shared)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 700, minHeight: 500)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if state.tab == .setup { state.refresh() }
        }
    }
}

// MARK: - Building blocks

struct PaneHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary)
        }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

struct Hint: View {
    let text: String
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

// MARK: - Setup

struct SetupPane: View {
    @ObservedObject var state: SettingsState

    var body: some View {
        PaneHeader(title: state.allReady ? L("You're all set") : L("Set up Veu"),
                   subtitle: L("Three things, once. Everything runs on this Mac unless you choose GLM online for Ask Veu."))
        Card {
            step(done: state.modelReady, number: 1, title: L("Speech model"),
                 detail: L("Whisper large-v3-turbo, 1.6 GB, downloaded once from Hugging Face.")) {
                if let p = state.downloadProgress {
                    ProgressView(value: p).frame(width: 140)
                    Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(.secondary)
                } else if !state.modelReady {
                    Button("Download") { state.onDownloadModel() }.buttonStyle(.borderedProminent)
                }
            }
            if let error = state.downloadError { Text(error).foregroundStyle(.red).font(.callout) }
            Divider()
            step(done: state.accessibility, number: 2, title: L("Accessibility"),
                 detail: L("Lets Veu notice your shortcut and paste the text for you.")) {
                if !state.accessibility { Button("Open Settings") { openPrivacy("Privacy_Accessibility") } }
            }
            Divider()
            step(done: state.microphone == .authorized, number: 3, title: L("Microphone"),
                 detail: L("Veu listens only while you hold the keys.")) {
                if state.microphone == .notDetermined {
                    Button("Allow") { AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { state.refresh() } } }
                } else if state.microphone != .authorized {
                    Button("Open Settings") { openPrivacy("Privacy_Microphone") }
                }
            }
        }
        if state.allReady {
            Card {
                Label("Try it: click in any text box, hold \(Prefs.shared.shortcuts[.dictate]?.title ?? "your keys") and speak.",
                      systemImage: "mic.fill")
            }
        }
    }

    private func step<Trailing: View>(done: Bool, number: Int, title: String, detail: String,
                                      @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.green : Color.primary.opacity(0.08)).frame(width: 28, height: 28)
                if done { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
                else { Text("\(number)").font(.system(size: 13, weight: .semibold)) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }
}

func openPrivacy(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var prefs: Prefs
    @State private var confirmReset = false
    @State private var appLanguage = AppLanguage.current

    var body: some View {
        PaneHeader(title: L("General"), subtitle: L("How Veu looks and behaves."))
        Card {
            Text("Language of Veu").font(.headline)
            HStack {
                Picker("", selection: $appLanguage) {
                    ForEach(AppLanguage.options, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                }
                .labelsHidden().frame(width: 200)
                .onChange(of: appLanguage) { _, code in AppLanguage.set(code) }
                Spacer()
                Button("Restart Veu") { AppLanguage.relaunch() }
            }
            Hint(text: L("Changes the menus and windows. Takes effect when Veu restarts."))
        }
        Card {
            Toggle("Open Veu when I log in", isOn: Binding(get: { prefs.openAtLogin }, set: { prefs.openAtLogin = $0 }))
            Toggle("Play a sound when recording starts and stops", isOn: $prefs.sounds)
            Toggle("Show the words in the notch while you speak", isOn: $prefs.livePreview)
            Picker("Videos and music on the speakers while you dictate", selection: $prefs.speakerMode) {
                ForEach(SpeakerMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Text("So they aren't written down. Muting is the safe choice, and the sound comes back the moment you stop. “Keep playing” uses Apple's echo cancellation (the one FaceTime uses) to take the sound out of what the microphone hears. It has limits: when something starts playing, the sound may cut out for a moment and your first words may be lost if you start talking right then, and while it plays, other apps' microphones are very quiet. (Veu doesn't do it while another app is using the microphone: then it mutes.) Headphones are never touched: their sound doesn't reach the microphone. Lectures never change the sound.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Card {
            HStack {
                Toggle("Keep my last \(Prefs.historyLimit) dictations in the Recent menu", isOn: $prefs.keepHistory)
                Spacer()
                Button("Clear") { prefs.clearHistory() }.disabled(prefs.history.isEmpty)
            }
            Hint(text: L("Kept only on this Mac. Click one in the menu-bar icon › Recent to copy it."))
        }
        Card {
            Text("Where Veu shows up").font(.headline)
            Picker("", selection: $prefs.placement) {
                ForEach(IndicatorPlacement.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup).labelsHidden()
        }
        Card {
            Text("Memory").font(.headline)
            Picker("Free the speech model's memory after", selection: $prefs.idleMinutes) {
                Text("2 minutes").tag(2)
                Text("10 minutes").tag(10)
                Text("30 minutes").tag(30)
                Text("1 hour").tag(60)
                Text("Never (fastest, uses ~1.9 GB)").tag(0)
            }
            Hint(text: L("While resting, Veu uses about 60 MB. When you start speaking it loads the model again (under a second), so you don't wait."))
        }
        HStack {
            Spacer()
            Button("Reset all settings…") { confirmReset = true }
                .confirmationDialog("Reset all settings to how they were at first?", isPresented: $confirmReset) {
                    Button("Reset", role: .destructive) { prefs.resetAll() }
                } message: { Text("Your word list is kept.") }
        }
    }
}

// MARK: - Keys

struct KeysPane: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        PaneHeader(title: L("Keys"), subtitle: L("Hold-down key combinations. Esc always cancels."))
        ForEach(Action.allCases) { action in
            Card {
                HStack {
                    Text(action.title).font(.headline)
                    Spacer()
                    Picker("", selection: binding(action)) {
                        ForEach(KeyCombo.presets) { combo in
                            Text(combo.isOff ? L("Off") : "\(combo.title)   \(combo.symbols)").tag(combo)
                        }
                    }
                    .labelsHidden().frame(width: 230)
                }
                Hint(text: action.help)
                if let clash = clash(for: action) {
                    Label("Same keys as \(clash.title). Pick another combination.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
                if prefs.shortcuts[action] == KeyCombo(fn: true) {
                    Hint(text: L("Tip: set System Settings › Keyboard › \"Press 🌐 key to\" to \"Do Nothing\", or macOS will also react to Fn."))
                }
            }
        }
        Card {
            HStack {
                Text("Microphone key (F5)").font(.headline)
                Spacer()
                Picker("", selection: $prefs.micKey) {
                    Text("Leave it to macOS").tag("")
                    ForEach(Action.allCases) { action in  // "Dictate (hold)" → "Dictate"
                        Text(action.title.components(separatedBy: " (")[0]).tag(action.rawValue)
                    }
                }
                .labelsHidden().frame(width: 230)
            }
            Hint(text: L("The key with a microphone on it, which macOS uses for Siri or its own dictation. Veu can use it too, besides the keys above. macOS gets it back when you quit Veu."))
        }
    }

    private func binding(_ action: Action) -> Binding<KeyCombo> {
        Binding(get: { prefs.shortcuts[action] ?? .off }, set: { prefs.shortcuts[action] = $0 })
    }

    private func clash(for action: Action) -> Action? {
        guard let mine = prefs.shortcuts[action], !mine.isOff else { return nil }
        return Action.allCases.first { $0 != action && prefs.shortcuts[$0] == mine }
    }
}

// MARK: - Languages

struct LanguagesPane: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        PaneHeader(title: L("Languages"), subtitle: L("What you speak. Veu writes in the language you spoke."))
        Card {
            Picker("Language", selection: $prefs.language) {
                Text("Detect automatically").tag("auto")
                Divider()
                ForEach(Languages.all, id: \.code) { Text($0.name).tag($0.code) }
            }
            .frame(maxWidth: 320)
            Hint(text: L("Choosing one language is a little faster and never guesses wrong."))
        }
        if prefs.language == "auto" {
            Card {
                Text("Detect between these").font(.headline)
                Hint(text: L("Tick only languages you actually speak. Fewer choices means fewer mistakes (Whisper alone often hears Catalan as Spanish)."))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(Languages.all, id: \.code) { lang in
                        Toggle(lang.name, isOn: Binding(
                            get: { prefs.autoLanguages.contains(lang.code) },
                            set: { on in
                                if on { prefs.autoLanguages.append(lang.code) }
                                else if prefs.autoLanguages.count > 1 { prefs.autoLanguages.removeAll { $0 == lang.code } }
                            }))
                    }
                }
            }
            if prefs.autoLanguages.count > 1 {
                Card {
                    Text("Give a language a boost").font(.headline)
                    Hint(text: L("A boosted language counts more when Veu isn't sure which one you're speaking, so short or quick sentences in it are recognised sooner. Useful for languages Whisper hears less well (it often takes Catalan for Spanish). When Veu is sure you're speaking another language, that one still wins. Too much, and your other languages start being written in the boosted one."))
                    ForEach(Languages.all.filter { prefs.autoLanguages.contains($0.code) }, id: \.code) { lang in
                        Picker(lang.name, selection: Binding(
                            get: { prefs.languageBoosts[lang.code] ?? 1 },
                            set: { value in prefs.languageBoosts[lang.code] = value == 1 ? nil : value })) {
                            Text("Normal").tag(1.0)
                            Text("A little more (1.5×)").tag(1.5)
                            Text("Twice (2×)").tag(2.0)
                            Text("Three times (3×)").tag(3.0)
                            Text("Five times (5×)").tag(5.0)
                            Text("Ten times (10×)").tag(10.0)
                        }
                        .frame(maxWidth: 360)
                    }
                }
            }
        }
    }
}

// MARK: - Writing

struct WritingPane: View {
    @ObservedObject var prefs: Prefs
    @State private var newApp: AppInfo?

    private var apps: [AppInfo] {
        prefs.styles.keys.compactMap(AppInfo.lookup).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        PaneHeader(title: L("Writing"), subtitle: L("How your words are tidied, and a style for each app."))
        Card {
            Toggle("Remove \"um\", \"uh\", \"ehm\" (works without AI)", isOn: $prefs.removeFillers)
            Toggle("Add a space when you dictate right after a word", isOn: $prefs.smartSpace)
            Toggle("In emails, put the greeting and the sign-off on their own lines", isOn: $prefs.letterLayout)
            Text("Say “new line” or “new paragraph” (“nova línia”, “punt i a part”, “nueva línea”, “punto y aparte”) to break the line. Gmail and Outlook in a browser count as email.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Card {
            HStack {
                Text("Style for other apps").font(.headline)
                Spacer()
                stylePicker($prefs.defaultStyle).frame(width: 260)
            }
            ForEach(WritingStyle.allCases) { s in
                Text("**\(s.title):** \(s.explanation)").font(.callout).foregroundStyle(.secondary)
            }
            if prefs.aiModel.isEmpty {
                Label("AI cleanup is off, so Casual, Proper and Tidy only remove ums and fix spacing. Turn it on in the AI tab.",
                      systemImage: "info.circle").font(.callout).foregroundStyle(.orange)
            }
        }
        Card {
            HStack {
                Text("Styles per app").font(.headline)
                Spacer()
                Button { addApp() } label: { Label("Add app…", systemImage: "plus") }
            }
            ForEach(apps) { app in
                HStack(spacing: 10) {
                    Image(nsImage: app.icon).resizable().frame(width: 22, height: 22)
                    Text(app.name)
                    Spacer()
                    stylePicker(Binding(get: { prefs.styles[app.id] ?? prefs.defaultStyle },
                                        set: { prefs.styles[app.id] = $0 })).frame(width: 260)
                    Button { prefs.styles[app.id] = nil } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Use the default style")
                }
            }
            Hint(text: L("Only apps installed on this Mac are listed."))
        }
    }

    private func stylePicker(_ selection: Binding<WritingStyle>) -> some View {
        Picker("", selection: selection) {
            ForEach(WritingStyle.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, prefs.styles[id] == nil { prefs.styles[id] = prefs.defaultStyle }
        }
    }
}

// MARK: - Words

struct WordsPane: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: SettingsState

    var body: some View {
        PaneHeader(title: L("Words"), subtitle: L("Names and words Veu should spell your way, in any language."))
        if !state.lastDictation.isEmpty {
            Card {
                Text("Last dictation").font(.headline)
                Text(state.lastDictation).textSelection(.enabled).foregroundStyle(.secondary)
                Hint(text: L("Spot a wrong word? Add it below, with the wrong spelling in \"Sometimes written as\"."))
            }
        }
        Card {
            HStack {
                Text("Word").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 180, alignment: .leading)
                Text("Sometimes written as (comma-separated)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("Always").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach($prefs.words) { $entry in
                HStack {
                    TextField("e.g. Claude", text: $entry.word).frame(width: 180)
                    TextField("e.g. Clàudia, Cloud", text: $entry.heardAs)
                    Toggle("Always", isOn: $entry.always).labelsHidden().toggleStyle(.checkbox)
                        .help(L("Replace even when Whisper was sure of what it heard"))
                    Button { prefs.words.removeAll { $0.id == entry.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            Button { prefs.words.append(WordEntry(word: "")) } label: { Label("Add word", systemImage: "plus") }
            Hint(text: L("A \"sometimes written as\" spelling is only swapped when Whisper wasn't sure what it heard, so if you really say \"Clàudia\", it stays Clàudia. Tick Always to swap it every time."))
            Toggle("When you correct a word right after dictating, offer to add it here", isOn: $prefs.learnCorrections)
            Hint(text: L("Every word here is also shown to Whisper before it listens, which helps it spell names right (Claude, Raspberry Pi, your friends' names). The \"sometimes written as\" spellings are then swapped for your word, whole words only."))
        }
    }
}

// MARK: - AI

struct AIPane: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: SettingsState

    @State private var hasKey: Bool?
    @State private var hasAssistantKey: Bool?

    var body: some View {
        PaneHeader(title: L("AI"), subtitle: L("Optional. A small local model tidies your dictations, and Ask Veu answers questions and changes text."))
        Card {
            Text("Model").font(.headline)
            if !state.ollamaRunning {
                Hint(text: L("AI features use Ollama (free, runs on this Mac). Install it from ollama.com, then come back here."))
                Button("Open ollama.com") { NSWorkspace.shared.open(URL(string: "https://ollama.com")!) }
            } else {
                Picker("", selection: $prefs.aiModel) {
                    Text("Off (fastest, no AI)").tag("")
                    ForEach(state.ollamaModels) { m in
                        Text("\(m.name)  ·  \(String(format: "%.1f", m.sizeGB)) GB").tag(m.name)
                    }
                }
                .pickerStyle(.radioGroup).labelsHidden()
                Hint(text: Lf("Smaller models are faster and use less memory. Veu loads the model while you speak and frees its memory as soon as it has answered. Recommended: %@ (about %@).", Ollama.recommended, Ollama.recommendedSize))
                if !state.ollamaModels.contains(where: { $0.name == Ollama.recommended }) {
                    Text("To get it, run this in Terminal:  ollama pull \(Ollama.recommended)").font(.callout.monospaced()).textSelection(.enabled)
                }
            }
        }
        Card {
            Text("Where Ask Veu answers").font(.headline)
            Picker("", selection: $prefs.askOnline) {
                Text("On this Mac (private, works without internet)").tag(false)
                Text("Online: GLM on your Hetzner account (uses no memory)").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if prefs.askOnline {
                Label("Your question, any text you had selected and the earlier messages of that conversation are sent to Hetzner's servers. Everything else stays on this Mac: your voice, dictations and lectures.", systemImage: "network")
                Toggle("Let it look at the screen when a question needs it", isOn: Binding(get: { prefs.askSeesScreen }, set: { on in
                    prefs.askSeesScreen = on
                    if on, !ScreenLook.allowed { ScreenLook.requestAccess() }
                }))
                Hint(text: L("For questions like \"what's this error?\". Veu then sends one picture of the screen you're on, with everything you can see on it, and the card says so. The picture isn't kept on this Mac."))
                if prefs.askSeesScreen, !ScreenLook.allowed {
                    HStack {
                        Label("macOS doesn't let Veu see the screen yet. Allow it, then open Veu again.", systemImage: "exclamationmark.triangle")
                        Button("Open System Settings") { ScreenLook.openSystemSettings() }
                    }
                }
                Toggle("Let it set alarms and open apps on this Mac", isOn: $prefs.askActs)
                Hint(text: L("\"Timer for 20 minutes\", \"alarm at 1:45\", \"open Calendar\". Alarms ring on your phone if the Veu app is connected, or here: then the Mac has to be awake with the lid open. The ones here are in the menu-bar icon, where you can remove them."))
                Toggle("Let it ask your own assistant", isOn: $prefs.askAssistant)
                Hint(text: L("Only if you run one yourself, for example on a home server: it can then answer about your calendar, email or plans. Its answers are sent to Hetzner with your question. The README explains how to connect one."))
                if prefs.askAssistant {
                    TextField("Name", text: $prefs.assistantName, prompt: Text("Name")).frame(maxWidth: 200)
                    TextField("Address", text: $prefs.assistantURL, prompt: Text(verbatim: "http://my-server:8790/ask"))
                    if prefs.assistant == nil {
                        Text("Write its address. It can start with http:// only on your own network or Tailscale; anywhere else it needs https://.").font(.callout).foregroundStyle(.secondary)
                    } else if hasAssistantKey == false {
                        Text("Store its key once: run this in Terminal and paste the key when it asks.")
                        Text(Assistant.keyCommand).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if let assistant = prefs.assistant {
                        Toggle(Lf("Let %@ set alarms on this Mac", assistant.name), isOn: $prefs.assistantAlarms)
                        Hint(text: Lf("Alarms you ask %@ for on this Mac ring here, as if you had asked Veu. Veu keeps one request waiting at it, so they arrive within seconds; it never connects to the Mac. Alarms you set with Veu are told to it, so it knows which you have. It only works if your assistant supports it (see the README).", assistant.name))
                    }
                }
                if hasKey == false {
                    Text("No key stored yet, so the model below answers. Run this in Terminal and paste your Hetzner key when it asks:")
                    Text(OnlineAI.keyCommand).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            Toggle("Change selected text right away", isOn: $prefs.askReplaces)
            Hint(text: L("When you ask for a change (\"make it shorter\"), the selected text changes where it is and ⌘Z undoes it. Off: the new text waits in the notch until you press Replace."))
            Divider()
            Text(prefs.askOnline ? L("Model on this Mac, for when online can't answer") : L("Model on this Mac")).font(.subheadline.weight(.semibold))
            Picker("", selection: $prefs.askModel) {
                Text("Same as above").tag("")
                ForEach(state.ollamaModels) { m in
                    Text("\(m.name)  ·  \(String(format: "%.1f", m.sizeGB)) GB").tag(m.name)
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Hint(text: Lf("Ask Veu (%@) answers questions and translates. A bigger model answers much better but needs more memory: Veu loads it only when you ask, and it frees the memory 2 minutes after the last answer. Recommended: %@.", prefs.shortcuts[.ask]?.title ?? "", Ollama.askRecommended))
            if state.ollamaRunning, !prefs.askOnline, !state.ollamaModels.contains(where: { $0.name == prefs.askModel || prefs.askModel.isEmpty }) {
                Text("To get it, run this in Terminal:  ollama pull \(Ollama.askRecommended)").font(.callout.monospaced()).textSelection(.enabled)
            }
        }
        .onAppear {
            OnlineAI.hasKey { hasKey = $0 }
            Assistant.hasKey { hasAssistantKey = $0 }
        }
        Card {
            Text("What the AI does").font(.headline)
            Label("Tidies each dictation in the style you chose for that app (Writing tab).", systemImage: "text.badge.checkmark")
            Label("Ask Veu: hold \(prefs.shortcuts[.ask]?.title ?? "the Ask Veu keys") to talk or tap to write. Ask anything, or select text and say what to change.", systemImage: "sparkles")
            Hint(text: L("If the model takes too long or changes too much, Veu pastes what you said instead."))
        }
    }
}

// MARK: - Lectures

struct LecturesPane: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: SettingsState
    @State private var voicesReady: Bool?
    @State private var confirming: URL?
    @State private var recent: [URL] = []

    var body: some View {
        PaneHeader(title: L("Lectures"), subtitle: L("Record a whole class and get a transcript with timestamps. All on this Mac."))
        Card {
            Label("Start from the menu-bar icon › Record a lecture\(keyHint). Hover over the notch for Pause and Stop.",
                  systemImage: "record.circle")
            Hint(text: L("Veu transcribes every five minutes while it records, so the transcript is ready a few seconds after you stop. Your Mac won't fall asleep while it records."))
        }
        Card {
            Text("Save transcripts in").font(.headline)
            HStack {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(prefs.lectureFolder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose…") { choose() }
                Button("Open") { open(prefs.lectureFolderURL) }
            }
            Hint(text: L("Tip: pick a folder inside your notes app (like an Obsidian vault) to find lectures with your notes."))
            Toggle("Also keep the audio (about 25 MB per hour)", isOn: $prefs.keepLectureAudio)
            Picker("If you start again soon after stopping", selection: $prefs.lectureContinueMinutes) {
                Text("Start a new lecture").tag(0)
                Text("Continue the last one (within 2 min)").tag(2)
                Text("Continue the last one (within 5 min)").tag(5)
                Text("Continue the last one (within 8 min)").tag(8)
            }
            Hint(text: L("Continuing adds the new part to the end of the last lecture (text and audio), with a note where recording stopped."))
        }
        Card {
            Toggle("Mark who is speaking (Speaker 1, Speaker 2…)", isOn: Binding(get: { prefs.lectureSpeakers }, set: { on in
                prefs.lectureSpeakers = on
                if on { prepareVoices() }
            }))
            Hint(text: L("For meetings and classes with questions. After you stop, Veu tells the voices apart on this Mac. It doesn't know whose they are, so put the names in yourself. People far from the microphone or talking at once can be mixed up. Needs about 22 MB of models, downloaded once from Hugging Face."))
            if prefs.lectureSpeakers, voicesReady == nil { Text("Getting the voice models…").font(.callout).foregroundStyle(.secondary) }
            if prefs.lectureSpeakers, voicesReady == false {
                HStack {
                    Label("Couldn't download the voice models.", systemImage: "exclamationmark.triangle")
                    Button("Try again") { prepareVoices() }
                }
            }
        }
        .onAppear { if prefs.lectureSpeakers { prepareVoices() } }
        Card {
            Toggle("Receive recordings from your phone", isOn: Binding(get: { prefs.phoneInbox }, set: { on in
                if on, prefs.phoneCode.isEmpty { prefs.phoneCode = PhoneInbox.newCode() }
                prefs.phoneInbox = on
            }))
            Hint(text: L("The Veu app for Android records, and this Mac transcribes and keeps it with your other lectures. Both need Tailscale, so recordings travel encrypted and only between your own devices. The README explains how to install it."))
            if prefs.phoneInbox {
                if let address = PhoneInbox.address() {
                    HStack { Text("Address"); Text(address).font(.body.monospaced()).textSelection(.enabled) }
                } else {
                    Label("Tailscale isn't connected on this Mac.", systemImage: "exclamationmark.triangle")
                }
                HStack {
                    Text("Code"); Text(prefs.phoneCode).font(.body.monospaced()).textSelection(.enabled)
                    Button("New code") { prefs.phoneCode = PhoneInbox.newCode() }
                }
            }
        }
        if !recent.isEmpty {
            Card {
                Text("Recent").font(.headline)
                ForEach(recent, id: \.self) { url in
                    HStack {
                        Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
                        Spacer()
                        if state.redoing == url {
                            ProgressView().controlSize(.small)
                        } else if hasAudio(url) {
                            Button("Transcribe again") { confirming = url }.disabled(state.redoing != nil)
                        }
                        Button("Copy text") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(LectureSession.plainText(of: url), forType: .string)
                        }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                Hint(text: L("Transcribe again listens to the saved audio once more, with the settings you have now. It takes a few minutes and keeps your Mac busy."))
            }
            .alert("Transcribe this lecture again?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
                Button("Transcribe again") { if let url = confirming { state.onTranscribeAgain(url) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The new text takes the place of the old one, which goes to the Trash with any changes you made in it.")
            }
        }
        Card {
            Label("Ask before you record other people. Many schools and countries require permission.",
                  systemImage: "hand.raised").font(.callout).foregroundStyle(.secondary)
        }
        Spacer().onAppear(perform: loadRecent)
    }

    private func prepareVoices() {
        voicesReady = Speakers.isReady ? true : nil
        if voicesReady == nil { Speakers.prepare { voicesReady = $0 } }
    }

    private func hasAudio(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("m4a").path)
    }

    private var keyHint: String {
        guard let combo = prefs.shortcuts[.lecture], !combo.isOff else { return L(" (or set a key in Keys)") }
        return Lf(" or press %@", combo.title)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = prefs.lectureFolderURL
        if panel.runModal() == .OK, let url = panel.url { prefs.lectureFolder = url.path; loadRecent() }
    }

    private func open(_ url: URL) {
        try? FileManager.default.createDirectory(at: prefs.lectureFolderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func loadRecent() {
        let files = (try? FileManager.default.contentsOfDirectory(at: prefs.lectureFolderURL,
                                                                   includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        recent = files.filter { $0.pathExtension == "md" && $0.lastPathComponent.hasPrefix("Lecture") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
            .prefix(5).map { $0 }
    }
}
