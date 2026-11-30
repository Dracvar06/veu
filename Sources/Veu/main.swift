import AppKit
import AVFoundation
import SwiftUI

// MARK: - Test modes (no menu bar)

let args = CommandLine.arguments
func arg(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

/// Waits for an async test to finish, then exits cleanly.
func runTest(_ body: (@escaping () -> Void) -> Void) -> Never {
    var finished = false
    body { finished = true }
    while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    exit(0)
}

// `Veu --render-notch out.png`: draws the notch view offscreen (for checking the design
// and for the README) without touching the screen.
if let out = arg(after: "--render-notch") {
    MainActor.assumeIsolated {
        let model = IndicatorModel()
        model.notch = CGSize(width: 185, height: 32)
        model.open = true
        model.level = 0.7
        model.state = args.contains("--result")
            ? .result("Moltes felicitats, Claude. Ha funcionat perfectament i ara ho provem al Finder.")
            : .handsFree
        let size = model.panelSize
        let view = IndicatorView(model: model).frame(width: size.width, height: size.height)
            .background(Color(white: 0.16))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: out))
            print("wrote \(out)")
        }
    }
    exit(0)
}

// `Veu --clean "some text"`: the no-AI cleanup.
if let text = arg(after: "--clean") {
    print(Prefs.shared.applyFixes(TextCleaner.clean(text)))
    exit(0)
}

// `Veu --ai MODEL STYLE "text"`: AI cleanup in a style (casual, proper, tidy).
if let i = args.firstIndex(of: "--ai"), i + 3 < args.count {
    let style = WritingStyle(rawValue: args[i + 2]) ?? .tidy
    runTest { done in
        let start = Date()
        Ollama.clean(args[i + 3], style: style, model: args[i + 1]) { out in
            print("\(Int(Date().timeIntervalSince(start) * 1000)) ms | \(out)")
            done()
        }
    }
}

// `Veu --command MODEL "instruction" ["selected text"]`: command mode.
if let i = args.firstIndex(of: "--command"), i + 2 < args.count {
    runTest { done in
        let start = Date()
        Ollama.command(args[i + 2], selection: i + 3 < args.count ? args[i + 3] : nil, model: args[i + 1]) { out in
            print("\(Int(Date().timeIntervalSince(start) * 1000)) ms | \(out ?? "(nothing)")")
            done()
        }
    }
}

// `Veu --transcribe file.wav [--lang ca]`: speech to text.
if let path = arg(after: "--transcribe") {
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: arg(after: "--model") ?? Settings.modelURL.path) { ok in
            guard ok, let samples = try? AudioRecorder.readFile(URL(fileURLWithPath: path)) else {
                print("ERROR: could not load model or audio")
                exit(1)
            }
            let start = Date()
            whisper.transcribe(samples: samples, language: arg(after: "--lang") ?? "auto",
                               candidates: Prefs.shared.autoLanguages, prompt: Prefs.shared.whisperPrompt) { text, used in
                print("language: \(used)")
                print("time_ms: \(Int(Date().timeIntervalSince(start) * 1000))")
                print("raw: \(text.trimmingCharacters(in: .whitespaces))")
                print("clean: \(Prefs.shared.applyFixes(TextCleaner.clean(text)))")
                whisper.unload(wait: true)
                done()
            }
        }
    }
}

// MARK: - The app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = Prefs.shared
    private let whisper = Whisper()
    private let recorder = AudioRecorder()
    private let hotkey = Hotkey()
    private let indicator = Indicator()
    private var statusItem: NSStatusItem!
    private var status = "Starting…"
    private var permissionTimer: Timer?
    private var idleUnload: DispatchWorkItem?

    /// What's happening right now.
    private enum Session: Equatable {
        case idle
        case recording(Action)
        case writing
    }
    private var session = Session.idle
    private var startedAt = Date()
    /// The app you were typing in when you started (for its writing style).
    private var targetApp: String?
    /// Command mode: the text that was selected when you started.
    private var selection: String?
    private var lastText = "" { didSet { SettingsWindowController.shared.state.lastDictation = lastText } }

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuIcon.image(recording: false)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        indicator.levelSource = { [weak self] in self?.recorder.level ?? 0 }
        indicator.onPauseToggle = { [weak self] in self?.togglePause() }
        indicator.onStop = { [weak self] in self?.finish() }
        indicator.onCopy = { [weak self] in
            guard let self else { return }
            Paster.copy(self.lastText)
            self.indicator.flash("Copied", seconds: 0.9)
        }
        hotkey.onPress = { [weak self] in self?.pressed($0) }
        hotkey.onRelease = { [weak self] in self?.released($0) }
        hotkey.onCancel = { [weak self] in self?.cancelled(escape: $0) }

        let settings = SettingsWindowController.shared.state
        settings.onDownloadModel = { [weak self] in self?.downloadModel() }

        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        ModelManager.shared.reuseExistingCopy()
        if ModelManager.shared.isReady {
            loadModelIfNeeded()
            scheduleIdleUnload()
        } else {
            status = "Needs the speech model"
        }
        startHotkeyWhenAllowed()
        settings.refresh()
        if !(AXIsProcessTrusted() && ModelManager.shared.isReady
             && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) {
            SettingsWindowController.shared.show(tab: .setup)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        _ = recorder.stop()
        whisper.unload(wait: true)
    }

    // MARK: Setup

    private func startHotkeyWhenAllowed() {
        if AXIsProcessTrusted(), hotkey.start() { return }
        status = "Needs Accessibility permission"
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted(), self.hotkey.start() else { return }
            timer.invalidate()
            self.status = ModelManager.shared.isReady ? "Ready" : "Needs the speech model"
            SettingsWindowController.shared.state.refresh()
        }
    }

    private func downloadModel() {
        let state = SettingsWindowController.shared.state
        state.downloadError = nil
        state.downloadProgress = 0
        status = "Downloading speech model…"
        ModelManager.shared.download(progress: { state.downloadProgress = $0 }) { [weak self] error in
            state.downloadProgress = nil
            state.downloadError = error.map { "Download failed: \($0.localizedDescription)" }
            state.refresh()
            if error == nil { self?.loadModelIfNeeded() } else { self?.status = "Needs the speech model" }
        }
    }

    private func loadModelIfNeeded() {
        guard !whisper.isLoadedOrLoading, ModelManager.shared.isReady else { return }
        status = "Loading speech model…"
        whisper.load(path: Settings.modelURL.path) { [weak self] ok in
            self?.status = ok ? "Ready" : "Speech model failed to load"
        }
    }

    /// Frees the model after the chosen idle time; the next dictation reloads it while you speak.
    private func scheduleIdleUnload() {
        idleUnload?.cancel()
        let testSeconds = UserDefaults.standard.object(forKey: "idleUnloadSeconds") as? Double
        guard testSeconds != nil || prefs.idleMinutes > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session == .idle else { return }
            self.whisper.unload()
            self.status = "Ready (resting to save memory)"
        }
        idleUnload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (testSeconds ?? Double(prefs.idleMinutes * 60)), execute: work)
    }

    // MARK: Keys

    private func pressed(_ action: Action) {
        switch action {
        case .handsFree:
            if session == .recording(.handsFree) { finish() } else { start(.handsFree) }
        case .dictate, .command:
            start(action)
        }
    }

    private func released(_ action: Action) {
        if action != .handsFree, session == .recording(action) { finish() }
    }

    private func cancelled(escape: Bool) {
        guard case .recording(let action) = session else { return }
        // Fn + Shift + arrow is a text-selection shortcut: if a key follows right after
        // starting hands-free, that's what you meant, so quietly stop.
        if action == .handsFree, !escape, Date().timeIntervalSince(startedAt) > 0.8 { return }
        _ = recorder.stop()
        session = .idle
        statusItem.button?.image = MenuIcon.image(recording: false)
        scheduleIdleUnload()
        if escape { indicator.flash("Cancelled", seconds: 0.9) } else { indicator.hide() }
    }

    // MARK: Recording

    private func start(_ action: Action) {
        guard session == .idle else { return }
        guard ModelManager.shared.isReady else {
            SettingsWindowController.shared.show(tab: .setup)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            indicator.flash("Allow the microphone in Veu Settings")
            SettingsWindowController.shared.show(tab: .setup)
            return
        }
        if action == .command, prefs.aiModel.isEmpty {
            indicator.flash("Command mode needs an AI model (Settings › AI)", seconds: 2.4)
            return
        }
        do {
            try recorder.start()
        } catch {
            indicator.flash("Microphone problem")
            Log.write("mic start failed: \(error.localizedDescription)")
            return
        }
        session = .recording(action)
        startedAt = Date()
        targetApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        selection = nil
        if action == .command { Paster.selectedText { [weak self] in self?.selection = $0 } }
        idleUnload?.cancel()
        loadModelIfNeeded()  // if it was resting, it loads while you speak
        play("Tink")
        statusItem.button?.image = MenuIcon.image(recording: true)
        indicator.show(action == .command ? .command : action == .handsFree ? .handsFree : .listening)
    }

    private func togglePause() {
        guard session == .recording(.handsFree) else { return }
        recorder.paused.toggle()
        indicator.setPaused(recorder.paused)
    }

    private func finish() {
        guard case .recording(let action) = session else { return }
        let samples = recorder.stop()
        statusItem.button?.image = MenuIcon.image(recording: false)
        scheduleIdleUnload()
        if action != .handsFree, Date().timeIntervalSince(startedAt) < 0.35 {  // a tap, not a dictation
            session = .idle
            indicator.hide()
            return
        }
        play("Pop")
        if AudioRecorder.rms(samples) < 0.002 {
            session = .idle
            indicator.flash("Didn't hear anything")
            return
        }
        session = .writing
        indicator.show(.writing)
        if action == .command {
            runCommand(samples)
        } else {
            runDictation(samples, style: prefs.style(for: targetApp))
        }
    }

    // MARK: Writing

    private func transcribe(_ samples: [Float], done: @escaping (String) -> Void) {
        // Half a second of silence at the end helps Whisper finish the last word.
        let padded = samples + [Float](repeating: 0, count: 8000)
        whisper.transcribe(samples: padded, language: prefs.language, candidates: prefs.autoLanguages,
                           prompt: prefs.whisperPrompt) { raw, _ in done(raw) }
    }

    /// Speech -> text -> fixes -> (AI in the app's style) -> paste.
    private func runDictation(_ samples: [Float], style: WritingStyle) {
        transcribe(samples) { [weak self] raw in
            guard let self else { return }
            let basic = self.prefs.applyFixes(TextCleaner.clean(raw, removeFillers: self.prefs.removeFillers && style != .exact))
            let model = self.prefs.aiModel
            if !model.isEmpty, style != .exact, basic.split(separator: " ").count >= 3 {
                Ollama.clean(basic, style: style, model: model) { ai in
                    self.deliver(self.prefs.applyFixes(ai), style: style)
                }
            } else {
                self.deliver(basic, style: style)
            }
        }
    }

    private func deliver(_ text: String, style: WritingStyle, smartSpace: Bool? = nil) {
        session = .idle
        indicator.hide()
        let final = style == .casual ? TextCleaner.dropFinalFullStop(text) : text
        guard !final.isEmpty else {
            indicator.flash("Didn't catch that")
            return
        }
        lastText = final
        Paster.paste(final, smartSpace: smartSpace ?? prefs.smartSpace) { [weak self] landed in
            // No text box took it (e.g. you were on the desktop): show it with a Copy button.
            if !landed { self?.indicator.offer(final) }
        }
    }

    /// Command mode: your spoken instruction is applied to the selected text (or writes new text).
    private func runCommand(_ samples: [Float]) {
        transcribe(samples) { [weak self] raw in
            guard let self else { return }
            let instruction = TextCleaner.clean(raw)
            guard !instruction.isEmpty else { return self.deliver("", style: .exact) }
            Ollama.command(instruction, selection: self.selection, model: self.prefs.aiModel) { result in
                guard let result else {
                    self.session = .idle
                    self.indicator.flash("The AI model didn't answer")
                    return
                }
                self.deliver(result, style: .exact, smartSpace: self.selection == nil && self.prefs.smartSpace)
            }
        }
    }

    /// Test hook: `open "veu://transcribe?file=/path/to.wav"` runs a file through the same steps
    /// as a real dictation (style of the frontmost app) and pastes the result where the cursor is.
    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let comps = URLComponents(string: string) else { return }
        if comps.host == "settings" {  // veu://settings/words
            let tab = SettingsTab(rawValue: comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            return SettingsWindowController.shared.show(tab: tab)
        }
        guard comps.host == "transcribe",
              let file = comps.queryItems?.first(where: { $0.name == "file" })?.value,
              let samples = try? AudioRecorder.readFile(URL(fileURLWithPath: file)),
              session == .idle else { return }
        idleUnload?.cancel()
        loadModelIfNeeded()
        session = .writing
        indicator.show(.writing)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self.runDictation(samples, style: self.prefs.style(for: app))
            self.scheduleIdleUnload()
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: "Veu: \(status)", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for action in Action.allCases {
            if let combo = prefs.shortcuts[action], !combo.isOff {
                menu.addItem(disabled("\(action.title.components(separatedBy: " (").first ?? ""):  \(combo.symbols)"))
            }
        }
        menu.addItem(.separator())

        let langItem = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        let auto = NSMenuItem(title: "Detect (\(prefs.autoLanguages.map(Languages.name).joined(separator: ", ")))",
                              action: #selector(pickLanguage(_:)), keyEquivalent: "")
        auto.representedObject = "auto"
        auto.target = self
        auto.state = prefs.language == "auto" ? .on : .off
        langMenu.addItem(auto)
        langMenu.addItem(.separator())
        for code in prefs.autoLanguages {
            let item = NSMenuItem(title: Languages.name(code), action: #selector(pickLanguage(_:)), keyEquivalent: "")
            item.representedObject = code
            item.target = self
            item.state = prefs.language == code ? .on : .off
            langMenu.addItem(item)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)

        let again = item("Paste last dictation again", #selector(pasteLast))
        again.isEnabled = !lastText.isEmpty
        menu.addItem(again)
        let copy = item("Copy last dictation", #selector(copyLast))
        copy.isEnabled = !lastText.isEmpty
        menu.addItem(copy)
        menu.addItem(.separator())
        let settings = item("Settings…", #selector(openSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit Veu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) { prefs.language = sender.representedObject as? String ?? "auto" }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func copyLast() { Paster.copy(lastText) }
    @objc private func pasteLast() {
        // Wait for the menu to close and focus to return to your app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Paster.paste(self.lastText) }
    }

    private func play(_ sound: String) {
        guard prefs.sounds else { return }
        NSSound(named: NSSound.Name(sound))?.play()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
