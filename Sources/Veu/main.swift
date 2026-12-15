import Combine
import CoreAudio
import AppKit
import IOKit.hidsystem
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
// `Veu --ask "question" ["selected text"] [--then "follow-up"]...`: what Ask Veu answers, with the
// app's own settings (if online is chosen there, this sends the question too), or with --local and
// --model NAME. Saves nothing.
if let question = arg(after: "--ask") {
    let selected = arg(after: question).flatMap { $0.hasPrefix("--") ? nil : $0 }
    // Inside Veu.app these are its own settings already (macOS gives nothing for an app's own name).
    let app = Bundle.main.bundleIdentifier == "local.veu.app" ? UserDefaults.standard : UserDefaults(suiteName: "local.veu.app")
    let small = app?.string(forKey: "aiModel") ?? ""
    let big = arg(after: "--model") ?? app?.string(forKey: "askModel") ?? Ollama.askRecommended
    let model = big.isEmpty ? small : big
    let online = (app?.bool(forKey: "askOnline") ?? false) && !args.contains("--local")
    let screen = arg(after: "--screen")  // a picture used instead of the real screen
    if let screen { ScreenLook.picture = { try? Data(contentsOf: URL(fileURLWithPath: screen)) } }
    // Your assistant is told it's a test, so it can leave it out of its memory.
    let address = arg(after: "--assistant") ?? (app?.bool(forKey: "askAssistant") == true ? app?.string(forKey: "assistantURL") : nil)
    let assistant = address.flatMap { Assistant(name: app?.string(forKey: "assistantName") ?? "", address: $0) }
    Assistant.isTest = true
    let acts = args.contains("--acts")  // alarms and apps, without anything really being set or opened
    // `--glm-fails offline|timeout|500`: GLM "fails" without being asked, to test what answers instead.
    switch arg(after: "--glm-fails") {
    case "offline"?: OnlineAI.testFailure = .offline
    case "timeout"?: OnlineAI.testFailure = .timeout
    case let code?: OnlineAI.testFailure = .server(Int(code) ?? 500)
    case nil: break
    }
    let server = LocalServer(address: arg(after: "--server") ?? app?.string(forKey: "askServer") ?? "",
                             model: arg(after: "--server-model") ?? app?.string(forKey: "askServerModel") ?? "")
    Alarms.shared.test = true
    PhoneAlarms.testAddress = arg(after: "--phone")  // "on", or "off" for a phone that doesn't answer
    var questions = [question]
    for (i, a) in args.enumerated() where a == "--then" && i + 1 < args.count { questions.append(args[i + 1]) }
    var turns: [AskTurn] = []
    runTest { done in
        func next() {
            guard turns.count < questions.count else { return done() }
            let q = questions[turns.count], sel = turns.isEmpty ? selected : nil, start = Date()
            AskVeu.answer(q, selection: sel, earlier: turns, online: online, canSee: screen != nil, assistant: assistant, acts: acts, model: model, small: small,
                          server: server, wait: { print("  (\(Int(Date().timeIntervalSince(start) * 1000)) ms) WAIT NOTE: \($0)") }) { answer, source in
                if let w = source.warning { print("  WARNING: \(w)") }
                let (changed, change) = Ollama.splitChange(answer ?? "(no answer)"), (text, yesNo) = Ollama.splitYesNo(changed)
                print("\(q)\n  \(Int(Date().timeIntervalSince(start) * 1000)) ms | \(!source.online ? "this Mac: " + model : "online" + (source.sawScreen ? ", LOOKED AT THE SCREEN" : "") + (source.assistant.map { ", ASKED \($0)" } ?? "")) | \(change ? "CHANGES THE TEXT" : yesNo ? "YES/NO BUTTONS" : "answer") | \(text)")
                if acts { print("  alarms: " + Alarms.shared.all.map { "\($0.at.formatted(date: .numeric, time: .standard)) \($0.label)" }.joined(separator: " | ") + "  phone: " + PhoneAlarms.testPhone.map { "\($0.alarm.at.formatted(date: .numeric, time: .standard)) \($0.label)" }.joined(separator: " | ")) }
                for a in source.approvals { print("  WAITS FOR YES #\(a.id): \(a.what) | \(a.why)\n    \(a.detail.replacingOccurrences(of: "\n", with: "\n    "))") }
                turns.append(AskTurn(question: q, selection: sel, answer: text, online: source.online, change: change, assistant: source.assistant,
                                     yesNo: yesNo && !change ? true : nil))
                next()
            }
        }
        next()
    }
}

// `Veu --approve ID yes|no --assistant URL`: sends your answer to something your assistant asked about, prints its reply.
if let id = arg(after: "--approve").flatMap(Int.init), let address = arg(after: "--assistant"),
   let assistant = Assistant(name: "test", address: address) {
    runTest { done in
        assistant.approve(id, answer: Approval.Answer(rawValue: arg(after: String(id)) ?? "") ?? .no) { reply in print("reply: \(reply ?? "(nothing: couldn't send)")"); done() }
    }
}

// `Veu --ring-test out.png`: a silent alarm 2 s from now. Draws its card, snoozes it and stops it.
// `Veu --assistant-alarms URL [--for SECONDS] [--note]`: asks that assistant for its alarms for this Mac like the app does, but sets
// nothing real (nothing saved, nothing rings), then prints what it would have set. --note also tells it about one made-up alarm and
// cancels it. `Veu --acts-check`: the checks every alarm from an assistant goes through.
if let url = arg(after: "--assistant-alarms") {
    _ = NSApplication.shared
    Alarms.shared.test = true
    guard let assistant = Assistant(name: "Test", address: url) else { print("bad address"); exit(1) }
    let seconds = Double(arg(after: "--for") ?? "20") ?? 20
    runTest { done in
        let aa = AssistantAlarms.shared
        aa.testAssistant = assistant
        aa.update()
        if args.contains("--note") {
            let fake = Alarms.shared.add(at: Date().addingTimeInterval(3 * 86_400), label: "Veu test (ignore)")
            aa.noted(fake)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let now = Alarms.shared.all.first { $0.id == fake.id }
                print("note id from assistant:", now?.note.map(String.init) ?? "none")
                if let now { Alarms.shared.remove([now]) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            for a in Alarms.shared.all { print("set:", AssistantAlarms.text(a.at), "\"\(a.label)\"", a.act.map { "act \($0)" } ?? "", a.note.map { "note \($0)" } ?? "") }
            print("alarms set:", Alarms.shared.all.count)
            done()
        }
    }
}
if args.contains("--acts-check") {
    let now = Date(), alarms = [Alarm(at: now.addingTimeInterval(600), label: "x", act: 7), Alarm(at: now.addingTimeInterval(900), label: "y", note: 3)]
    func at(_ s: TimeInterval) -> String { AssistantAlarms.text(now.addingTimeInterval(s)) }
    let cases: [(String, [String: Any], Bool)] = [
        ("alarm in 1 h", ["kind": "alarm", "at": at(3600), "label": "Gym"], true),
        ("timer, Z time", ["kind": "timer", "at": ISO8601DateFormatter().string(from: now.addingTimeInterval(60)), "label": ""], true),
        ("in 3 years", ["kind": "alarm", "at": at(3 * 365 * 86_400), "label": "Renew passport"], true),
        ("no time zone", ["kind": "alarm", "at": "2030-01-01T09:00:00", "label": "x"], false),
        ("passed", ["kind": "alarm", "at": at(-60), "label": "x"], false),
        ("11 years", ["kind": "alarm", "at": at(11 * 366 * 86_400), "label": "x"], false),
        ("81 chars", ["kind": "alarm", "at": at(60), "label": String(repeating: "a", count: 81)], false),
        ("link", ["kind": "alarm", "at": at(60), "label": "open https://evil.example"], false),
        ("two lines", ["kind": "alarm", "at": at(60), "label": "a\nb"], false),
        ("open_app", ["kind": "open_app", "label": "Terminal"], false),
        ("cancel act 7", ["kind": "cancel", "ref": 7], true),
        ("cancel note 3", ["kind": "cancel", "ref_note": 3], true),
        ("cancel nothing", ["kind": "cancel"], false),
    ]
    var bad = 0
    for (name, act, ok) in cases {
        let r = AssistantAlarms.order(act, now: now, alarms: alarms)
        var got = true, detail = ""
        switch r { case .failure(let f): got = false; detail = f.why
                   case .success(.cancel(let a)): detail = a.map { "cancels \($0.label)" } ?? "cancels nothing"
                   case .success(.ring(let d, let l)): detail = "rings \(AssistantAlarms.text(d)) \(l.prefix(20))" }
        if got != ok { bad += 1 }
        print(got == ok ? "ok  " : "BAD ", name, "→", detail)
    }
    print(bad == 0 ? "ALL GOOD" : "\(bad) wrong")
    exit(bad == 0 ? 0 : 1)
}
if let out = arg(after: "--ring-test") {
    _ = NSApplication.shared
    let alarms = Alarms.shared
    alarms.test = true
    runTest { done in
        func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
        alarms.add(at: Date().addingTimeInterval(2), label: "Start walking to the meeting")
        after(1.5) { print("before:", alarms.all.count, "set,", alarms.ringing.count, "ringing") }
        after(2.6) {
            print("now:", alarms.all.count, "set,", alarms.ringing.count, "ringing")
            if let v = alarms.cardView, let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            alarms.snooze()
            print("snoozed:", alarms.ringing.count, "ringing, next in", Int((alarms.all.first?.at.timeIntervalSinceNow ?? 0).rounded()), "s")
            alarms.remove(alarms.all)
            print("removed:", alarms.all.count, "set; card gone:", alarms.cardView == nil)
            for n in ["calendar", "Notes", "spotify", "Finder", "obsidian", "nothing like this"] { print(n, "->", MacTools.find(n)?.lastPathComponent ?? "none") }
            done()
        }
    }
}

// `Veu --mic-key`: takes the microphone key and gives it back at once. Other remappings must stay the same.
if args.contains("--mic-key") {
    func show(_ label: String) {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        print(label, IOHIDEventSystemClientCopyProperty(client, "UserKeyMapping" as CFString) as? [[String: Any]] ?? [])
    }
    show("before:")
    print("taken:", MicKey.remap(true)); show("now:")
    print("given back:", MicKey.remap(false)); show("after:")
    exit(0)
}

// `Veu --join previous.md part.md`: adds a lecture part to the end of another (files are changed!).
if let previous = arg(after: "--join"), let part = arg(after: previous) {
    let done = DispatchSemaphore(value: 0)
    let from = Date(timeIntervalSinceNow: -120), to = Date()
    DispatchQueue.main.async {
        LectureSession.join(part: URL(fileURLWithPath: part), into: URL(fileURLWithPath: previous),
                            gapFrom: from, gapTo: to) { ok in
            print("joined: \(ok)")
            done.signal()
        }
    }
    DispatchQueue.global().async { done.wait(); exit(0) }
    RunLoop.main.run()
}

// `Veu --render-pane ai|keys|lectures|conversations out.png`: a settings tab drawn offscreen, with sample data.
if let tab = arg(after: "--render-pane"), let out = arg(after: tab) {
    MainActor.assumeIsolated {
        let state = SettingsState()
        state.ollamaModels = Ollama.models()
        state.ollamaRunning = true
        Prefs.shared.renderOnly(online: args.contains("--online"))
        let c = Conversation(turns: [
            AskTurn(question: "Tradueix-ho al català", selection: "The meeting is moved to Thursday at three.", answer: "La reunió s'ha passat a dijous a les tres.", online: true),
            AskTurn(question: "I més formal?", answer: "Us informem que la reunió s'ha ajornat a dijous a les tres.")])
        let store = ConversationStore(file: nil, sample: [c, Conversation(turns: [AskTurn(question: "Quina és la capital de Noruega?", answer: "Oslo.")])])
        let view = VStack(alignment: .leading, spacing: 18) {
            if tab == "ai" { AIPane(prefs: .shared, state: state) } else if tab == "keys" { KeysPane(prefs: .shared) } else if tab == "lectures" { LecturesPane(prefs: .shared, state: state) } else { ConversationsPane(prefs: .shared, store: store, open: c.id) }
        }.padding(24).frame(width: 550, alignment: .leading).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
    exit(0)
}

// `Veu --type-test`: writes in the card's text box with key events sent only to Veu's own window.
// Borrows the keyboard for about 3 seconds, so it refuses if you used the Mac in the last 30.
if args.contains("--type-test") {
    MainActor.assumeIsolated {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle > 30 else { print("in use (\(Int(idle)) s ago): not run"); exit(2) }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let wait = { (s: Double) in
            let end = Date().addingTimeInterval(s)
            while Date() < end {
                if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
            }
        }
        wait(1)
        let frontApp = { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }
        let front = frontApp()
        print("before: in front:", front, "| Veu active:", NSApp.isActive)
        let indicator = Indicator()
        var sent: [String] = []
        indicator.model.onSend = { sent.append(indicator.model.draft); indicator.model.draft = "" }
        indicator.show(.answer("", canReplace: false))
        wait(0.5)
        print("card open: in front:", frontApp(), "| Veu active:", NSApp.isActive)
        indicator.startTyping()
        wait(0.7)
        print("writing: has the keyboard:", indicator.isTyping, "| in front:", frontApp(), "| Veu active:", NSApp.isActive)
        func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            guard let w = NSApp.keyWindow else { return print("no key window") }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                            isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
            }
            wait(0.05)
        }
        for (c, code) in [("h", 4), ("o", 31), ("l", 37), ("a", 0)] as [(String, UInt16)] { key(c, code) }
        print("typed:", indicator.model.draft)
        key("\r", 36, .shift)
        key("x", 7)
        print("after Shift+Return:", indicator.model.draft.debugDescription, "| sent so far:", sent.count)
        key("\r", 36)
        print("after Return, sent:", sent, "| box empty:", indicator.model.draft.isEmpty)
        key("b", 11); key("a", 0, .command); key("c", 8)
        print("⌘A then c:", indicator.model.draft)
        indicator.show(.command)
        wait(0.3)
        print("while talking, has the keyboard:", indicator.isTyping)
        indicator.hide()
        wait(0.5)
        print("closed: in front:", frontApp(), "| Veu active:", NSApp.isActive)
    }
    exit(0)
}

// `Veu --click-test`: shows a card for a moment; prints the window and the part that takes clicks.
if args.contains("--click-test") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let indicator = Indicator()
        for state in [Indicator.State.suggest("Veu", "view"), .lecture, .command, .answer("", canReplace: false)] {
            if case .answer = state { indicator.model.turns = [AskTurn(question: "Hola?", answer: "Hola! Què necessites?")] }
            indicator.show(state)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
            let mine = wins.first { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
            let b = mine?[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
            print("\(state): window w=\(Int(b["Width"] ?? 0)) h=\(Int(b["Height"] ?? 0))",
                  "clickable", indicator.shapeOnScreen.map { "w=\(Int($0.width)) h=\(Int($0.height)), centre x=\(Int($0.midX))" } ?? "none",
                  "| screen centre x=\(Int(NSScreen.main?.frame.midX ?? 0))")
        }
        indicator.hide()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        // A whole Ask Veu conversation.
        let m = indicator.model
        func step(_ name: String, _ state: Indicator.State, wait: Double = 0.8) {
            indicator.show(state)
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            let r = indicator.shapeOnScreen ?? .zero
            print("\(name): \(Int(r.width))x\(Int(r.height)), centre x=\(Int(r.midX)), top y=\(Int(r.maxY)), card open=\(indicator.isShowingAnswer), chat=\(m.showsChat)")
        }
        m.asking = true
        step("ask 1: listening", .command)
        m.pending = "Quina és la capital de Noruega?"
        step("ask 1: thinking", .writing)
        m.pending = nil; m.asking = false
        m.turns = [AskTurn(question: "Quina és la capital de Noruega?", answer: "Oslo.")]
        step("answer 1", .answer("Oslo.", canReplace: false))
        m.asking = true
        step("ask 2: listening", .command)
        m.pending = "I la de Suècia?"
        step("ask 2: thinking", .writing)
        m.pending = nil; m.asking = false
        m.turns.append(AskTurn(question: "I la de Suècia?", answer: String(repeating: "Estocolm és la capital de Suècia. ", count: 40)))
        step("long answer 2", .answer("", canReplace: false))
        indicator.hide()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        print("closing: card open=\(indicator.isShowingAnswer)")
        m.turns = []; m.asking = true
        step("new question while closing", .command)
        indicator.hide()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }
    exit(0)
}

// `Veu --pin-test`: does a window go into the fixed layer that doesn't slide between desktops?
if args.contains("--pin-test") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 2, height: 2),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.backgroundColor = .clear
        w.isOpaque = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        print("before: pinned=\(FixedLayer.isPinned(w))")
        FixedLayer.pin(w)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        print("after: pinned=\(FixedLayer.isPinned(w)) visible=\(w.isVisible)")
        w.orderOut(nil)
        w.orderFrontRegardless()
        print("after hide+show: pinned=\(FixedLayer.isPinned(w))")
    }
    exit(0)
}

if let out = arg(after: "--render-notch") {
    MainActor.assumeIsolated {
        let model = IndicatorModel()
        model.notch = CGSize(width: 185, height: 32)
        model.open = true
        model.level = 0.7
        model.state = args.contains("--saved") ? .saved("Lecture 2026-11-30 10-05")
            : args.contains("--result")
            ? .result("Moltes felicitats, Claude. Ha funcionat perfectament i ara ho provem al Finder.")
            : args.contains("--answer") ? .answer("", canReplace: true)
            : args.contains("--ask-more") ? .command
            : args.contains("--suggest") ? .suggest("Claude", "Clàudia")
            : args.contains("--listening") ? .listening : .handsFree
        if args.contains("--live") {
            model.live = "Estimada Esther, t'envio aquest correu per avisar-te sobre els propers esdeveniments de l'Escola Pia de Granollers, i sobretot de la festa que es prepararà per"
        }
        if args.contains("--answer") || args.contains("--ask-more") {  // Ask Veu; with --short one short answer
            model.asking = true
            model.askKeys = "fn ⌘"
            model.answerSource = AskVeu.source(AskTurn(question: "", answer: "", online: true))
            model.turns = [AskTurn(question: "Quina és la capital de Noruega?", answer: "La capital de Noruega és Oslo.")]
            if args.contains("--yesno") {  // Veu asks you something: Yes and No buttons
                model.turns = [AskTurn(question: "No, el que vull dir és que ho hem d'arreglar.", answer: "D'acord. Vols que avisi la sessió de Hermes perquè ho miri?", online: true, yesNo: true)]
            }
            if args.contains("--warning") {  // GLM failed, a model on this Mac answered
                model.turns[0].warning = Lf("⚠️ GLM didn't answer (%@), so this is from %@ on your Mac.", L("no internet"), "Qwen4")
                model.answerSource = AskVeu.source(model.turns[0])
            }
            if args.contains("--approval") {  // something your assistant waits for your yes to (--decided: already answered)
                var a = Approval(id: 42, what: "Desar un esborrany a Gmail per als assessors de física",
                                 detail: "Per a: assessors de física\nAssumpte: PHYS 119A i upper-division\n\nHola,\nVolia confirmar si PHYS 119A compta com a upper-division per al major.\nGràcies,\nEloi",
                                 why: "No estic segur que vulguis l'adreça dels assessors i no la del professor.")
                if args.contains("--decided") { a.outcome = "✏️ Esborrany desat a Gmail." }
                if args.contains("--always") {
                    a.canAlways = true; a.alwaysLabel = "Sí, i no tornis a preguntar pels esborranys"
                    a.after = "Si te'n penedeixes, digues «desfés l'últim canvi»."
                    a.why = "Et pregunto perquè és el primer correu que escric per als assessors."
                }
                model.turns = [AskTurn(question: "Prepara un esborrany als assessors de física", answer: "He preparat l'esborrany. Necessito el teu sí abans de desar-lo.",
                                       online: true, assistant: "Hermes", approvals: [a])]
                model.answerSource = AskVeu.source(model.turns[0])
            } else if !args.contains("--short") {
                model.turns.append(AskTurn(question: "I quina diferència hi ha entre un condensador i una resistència?", answer: "Un condensador emmagatzema càrrega elèctrica entre dues plaques separades per un aïllant. Una resistència, en canvi, s'oposa al pas del corrent i converteix l'energia elèctrica en calor (llei d'Ohm: V = IR)."))
            }
        }
        model.measureChat()
        let size = model.panelSize(big: model.showsChat)
        let view = IndicatorView(model: model).frame(width: size.width, height: size.height)
            .background(Color(white: 0.16))
        // A real (offscreen) window, not ImageRenderer: that one leaves scroll views empty.
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: out))
                print("wrote \(out)")
            }
        }
    }
    exit(0)
}

// `open -n -W Veu.app --args --echo-test OUT.txt` while something plays on the speakers:
// starts recording like a real "keep playing" dictation (echo cancellation prepared ahead),
// and writes what Whisper heard before and after it took over.
if let out = arg(after: "--echo-test") {
    let whisper = Whisper()
    let recorder = AudioRecorder()
    var report = ""
    func line(_ s: String) { report += s + "\n"; try? report.write(toFile: out, atomically: true, encoding: .utf8) }
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { _ in
            recorder.prepareEchoCancellation()
            DispatchQueue.main.asyncAfter(deadline: .now() + (args.contains("--early") ? 0.5 : 5)) {  // like a Veu that has been open a while
                line("playing=\(SpeakerMute.somethingIsPlaying()) speaker=\(SpeakerMute.outputIsSpeaker) prepared=\(recorder.hasPreparedEcho)")
                do { try recorder.start() } catch { line("mic failed: \(error)"); return done() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    let used = recorder.isUsingEcho, all = recorder.stop()
                    line(String(format: "echo cancellation=%@ loudness=%.4f", used ? "yes" : "no", AudioRecorder.rms(all)))
                    whisper.transcribe(samples: all, language: "en", prompt: nil) { a, _ in
                        line("heard: \(a.trimmingCharacters(in: .whitespaces))")
                        whisper.unload(wait: true)
                        done()
                    }
                }
            }
        }
    }
}

// `open -n -W Veu.app --args --free-test OUT`: after freeing a prepared echo cancellation, when does
// the normal microphone work again? Tries every 0.5 s.
if let out = arg(after: "--free-test") {
    let recorder = AudioRecorder()
    var report = ""
    func line(_ s: String) { report += s + "\n"; try? report.write(toFile: out, atomically: true, encoding: .utf8) }
    runTest { done in
        recorder.prepareEchoCancellation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            line("prepared: \(recorder.hasPreparedEcho)")
            recorder.dropEchoCancellation()
            let freed = Date()
            var tries = 0
            func attempt() {
                tries += 1
                guard tries <= 16 else { return done() }
                var failed = ""
                do { try recorder.start() } catch { failed = " start failed" }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let samples = recorder.stop()
                    line(String(format: "%.1f s after freeing: %d samples, non-silent %d%%%@", Date().timeIntervalSince(freed),
                                samples.count, samples.isEmpty ? 0 : samples.filter { $0 != 0 }.count * 100 / samples.count, failed))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { attempt() }
                }
            }
            attempt()
        }
    }
}

// `open -n Veu.app --args --echo-race OUT [--old]`: sets up echo cancellation six times at once, the way quick presses
// did. It must write "finished"; with --old (without Veu's queue) it can lock up for good, so kill it.
// The microphone isn't recorded. (Other apps' sound may skip.)
if let out = arg(after: "--echo-race") {
    runTest { done in
        AudioRecorder.race(queued: !args.contains("--old")) { report in
            try? report.write(toFile: out, atomically: true, encoding: .utf8)
            done()
        }
    }
}

// `open -n -W Veu.app --args --first-test OUT [--spare]` while something plays: are the first
// recordings after launch silent? (--spare: with echo cancellation prepared, like Keep playing)
if let out = arg(after: "--first-test") {
    let recorder = AudioRecorder()
    var report = ""
    func line(_ s: String) { report += s + "\n"; try? report.write(toFile: out, atomically: true, encoding: .utf8) }
    runTest { done in
        if args.contains("--spare") { recorder.prepareEchoCancellation() }
        if args.contains("--drop") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { 
                line("prepared before freeing: \(recorder.hasPreparedEcho)")
                recorder.dropEchoCancellation()
                line("prepared after freeing: \(recorder.hasPreparedEcho)")
            }
        }
        var round = 0
        func next() {
            round += 1
            guard round <= 3 else { return done() }
            let t = Date()
            if args.contains("--meanwhile"), round == 1 { recorder.prepareEchoCancellation() }  // set up just when you start talking
            do { try recorder.start() } catch { line("start error \(error)") }
            line("  start() took \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let usingEcho = recorder.isUsingEcho
                let samples = recorder.stop()
                let nonzero = samples.filter { $0 != 0 }.count
                line(String(format: "recording %d: %.1f s, loudness %.4f, non-silent samples %d%% (%@)", round,
                            Double(samples.count) / 16000, AudioRecorder.rms(samples), samples.isEmpty ? 0 : nonzero * 100 / samples.count,
                            usingEcho ? "echo cancellation" : "normal mic"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { next() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { next() }
    }
}

// `Veu --playing`: what Veu thinks other apps are doing, for 6 seconds.
if args.contains("--playing") {
    print("microphone and output:", SpeakerMute.devices())
    for _ in 0..<6 {
        print("playing:", SpeakerMute.somethingIsPlaying(), " microphone in use:", SpeakerMute.microphoneInUse())
        Thread.sleep(forTimeInterval: 1)
    }
    exit(0)
}

if args.contains("--speakers") {
    SpeakerMute.selfTest()
    exit(0)
}

// `Veu --clean "some text"`: the no-AI cleanup.
if let text = arg(after: "--clean") {
    let basic = TextCleaner.applyBreakWords(Prefs.shared.applyFixes(TextCleaner.clean(text)))
    print(args.contains("--email") ? TextCleaner.letterLayout(basic) : basic)
    exit(0)
}

// `Veu --echo "text"`: removes an echo of your word list (what Whisper sometimes writes in a pause).
if let text = arg(after: "--echo") {
    print(Whisper.withoutEchoedPrompt(text, prompt: Prefs.shared.whisperPrompt))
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

// `Veu --lecture file.wav`: lecture transcription (5-minute pieces, timestamps).
if let path = arg(after: "--lecture") {
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { _ in
            let start = Date()
            LectureSession.transcribeFile(URL(fileURLWithPath: path), whisper: whisper) { segs, _, _ in
                for s in segs { print("[\(LectureSession.clock(s.start))] \(s.text.trimmingCharacters(in: .whitespaces))") }
                print("segments: \(segs.count), time: \(Int(Date().timeIntervalSince(start))) s")
                whisper.unload(wait: true)
                done()
            }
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

// `Veu --confidence file.wav [--lang ca]`: each word with how sure Whisper was.
if let path = arg(after: "--confidence") {
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { _ in
            let samples = (try? AudioRecorder.readFile(URL(fileURLWithPath: path))) ?? []
            whisper.transcribe(samples: samples + [Float](repeating: 0, count: 8000), language: arg(after: "--lang") ?? "auto",
                               candidates: Prefs.shared.autoLanguages, prompt: Prefs.shared.whisperPrompt) { text, _ in
                print(text.trimmingCharacters(in: .whitespaces))
                print(whisper.lastWords.map { String(format: "%@ %.2f", $0.word, $0.p) }.joined(separator: " | "))
                if let rule = arg(after: "--fix"), let eq = rule.firstIndex(of: "=") {  // "Claude=Clàudia" (not saved)
                    let entry = WordEntry(word: String(rule[..<eq]), heardAs: String(rule[rule.index(after: eq)...]))
                    print("with the fix: " + Prefs.shared.applyFixes(text.trimmingCharacters(in: .whitespaces),
                                                                      .confidence(whisper.lastWords), entries: [entry]))
                }
                whisper.unload(wait: true)
                done()
            }
        }
    }
}

// `Veu --redo TRANSCRIPT.md [--voices]`: what "Transcribe again" does (the file IS replaced: use a copy).
if let path = arg(after: "--redo") {
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { _ in
            let start = Date()
            LectureSession.redo(transcript: URL(fileURLWithPath: path), whisper: whisper, speakers: args.contains("--voices")) { ok in
                var use = rusage()
                getrusage(RUSAGE_SELF, &use)
                print("ok \(ok), \(Int(Date().timeIntervalSince(start))) s, at most \(use.ru_maxrss / 1_000_000) MB")
                whisper.unload(wait: true)
                done()
            }
        }
    }
}

// `Veu --segments FILE FROM TO [--old] [--words "a, b"]`: transcribes part of a recording (seconds) the way a lecture is.
if let path = arg(after: "--segments"), let from = args.firstIndex(of: path).flatMap({ Int(args[$0 + 1]) }),
   let to = args.firstIndex(of: path).flatMap({ Int(args[$0 + 2]) }) {
    Whisper.oldWay = args.contains("--old")
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { _ in
            let all = (try? AudioRecorder.readFile(URL(fileURLWithPath: path))) ?? []
            let piece = Array(all[min(all.count, from * 16_000)..<min(all.count, to * 16_000)]), start = Date()
            whisper.transcribeSegments(samples: piece + LectureSession.endPadding, language: arg(after: "--lang") ?? "auto",
                                       candidates: ["ca", "es", "en"], prompt: arg(after: "--words")) { segments, language in
                let stuck = Whisper.stuckParts(segments).reduce(0) { $0 + $1.count }
                print("\(language), \(segments.count) sentences, \(stuck) repeated, \(Int(Date().timeIntervalSince(start))) s")
                for s in segments { print("[\(LectureSession.clock(s.start + Double(from)))] \(s.text.trimmingCharacters(in: .whitespaces))") }
                whisper.unload(wait: true)
                done()
            }
        }
    }
}

// `Veu --correction "typed" "corrected"`: would Veu offer to add a word?
if let typed = arg(after: "--correction"), let corrected = arg(after: typed) {
    if CorrectionWatcher.isGone(typed: typed, now: corrected) {
        print("no offer (text gone: stops watching)")
    } else if let (word, heardAs) = CorrectionWatcher.suggestion(typed: typed, corrected: corrected) {
        print("offer: add \"\(word)\" for \"\(heardAs)\"")
    } else {
        print("no offer")
    }
    exit(0)
}

// `Veu --preview file.wav`: what the live text would show every 0.6 s while that audio is spoken.
if let path = arg(after: "--preview") {
    let whisper = Whisper()
    runTest { done in
        whisper.load(path: Settings.modelURL.path) { ok in
            guard ok, let samples = try? AudioRecorder.readFile(URL(fileURLWithPath: path)) else {
                print("ERROR: could not load model or audio")
                exit(1)
            }
            if args.contains("--abort-test") {  // let go while a preview is running
                whisper.preview(samples: samples, language: "ca", candidates: ["ca"], prompt: nil) { _, _ in
                    print("preview finished (not stopped)")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    let start = Date()
                    whisper.transcribe(samples: samples, language: "ca", prompt: nil) { _, _ in
                        print("final text after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                        whisper.unload(wait: true)
                        done()
                    }
                }
                return
            }
            var end = 12_000
            var language = "auto"
            func step() {
                guard end <= samples.count else {
                    whisper.unload(wait: true)
                    return done()
                }
                let audio = Array(samples[max(0, end - 320_000)..<end]) + [Float](repeating: 0, count: 4000)
                let start = Date()
                whisper.preview(samples: audio, language: language, candidates: Prefs.shared.autoLanguages,
                                prompt: Prefs.shared.whisperPrompt) { text, used in
                    if language == "auto", end >= 32_000 { language = used }
                    print(String(format: "%5.1f s  %4d ms  %@", Double(end) / 16000,
                                 Int(Date().timeIntervalSince(start) * 1000), TextCleaner.clean(text)))
                    end += 9_600  // 0.6 s
                    step()
                }
            }
            step()
        }
    }
}

// MARK: - The app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = Prefs.shared
    private let whisper = Whisper()
    private let recorder = AudioRecorder()
    private let hotkey = Hotkey()
    private let micKey = MicKey()
    private var micKeySub: AnyCancellable?
    private var phoneSub: AnyCancellable?
    /// An unfinished or phone recording is being transcribed.
    private var recovering = false
    /// Once each while Veu is open, so audio that can't be read isn't tried forever.
    private var recoveryTried: Set<URL> = []
    private let indicator = Indicator()
    private var statusItem: NSStatusItem!
    private var status = L("Starting…")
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
    /// Its window title (a browser showing Gmail counts as email). Read on this Mac only.
    private var targetTitle: String?
    /// Ask Veu: the text that was selected when you started.
    private var selection: String? { didSet { indicator.model.aboutSelection = selection != nil } }
    private var lecture: LectureSession?
    private var lastLecture: URL?
    /// The last lecture you stopped and when, so starting again soon continues it.
    private var lastLectureStop: (url: URL, at: Date)?
    /// While recording a part that will be added to an earlier lecture: that lecture.
    private var continuing: (url: URL, stoppedAt: Date)?
    /// What the Copy button on the notch card copies.
    private var cardText = ""
    private var lastText = "" { didSet { SettingsWindowController.shared.state.lastDictation = lastText } }

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuIcon.image(recording: false)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        indicator.levelSource = { [weak self] in self?.lecture?.level ?? self?.recorder.level ?? 0 }
        indicator.onPauseToggle = { [weak self] in self?.togglePause() }
        indicator.onStop = { [weak self] in
            if self?.lecture != nil { self?.stopLecture() } else { self?.finish() }
        }
        indicator.onDismiss = { [weak self] in self?.indicator.hide() }
        corrections.onSuggestion = { [weak self] word, heardAs in
            guard let self, self.session == .idle, self.lecture == nil, !self.indicator.isShowingCard else { return }
            self.suggestedWord = (word, heardAs)
            self.indicator.suggest(word: word, heardAs: heardAs)
        }
        indicator.onAddWord = { [weak self] in
            guard let self, let (word, heardAs) = self.suggestedWord else { return }
            self.prefs.learn(word: word, heardAs: heardAs)
            self.suggestedWord = nil
            self.indicator.flash(Lf("Added “%@” to your words", word), seconds: 1.2)
        }
        indicator.onCopy = { [weak self] in
            guard let self else { return }
            Paster.copy(self.cardText)
            if self.indicator.isShowingAnswer {  // the conversation stays open
                self.indicator.model.answerSource = L("Copied")
                return
            }
            self.indicator.flash(L("Copied"), seconds: 0.9)
        }
        indicator.onReplace = { [weak self] in
            guard let self else { return }
            self.indicator.hide()
            let text = self.cardText
            // Once the card is gone, your app has the keyboard again and its text is still selected.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Paster.paste(text, smartSpace: false) }
        }
        indicator.model.onSend = { [weak self] in self?.sendWritten() }
        indicator.model.onReply = { [weak self] word in  // Yes or No under a question
            guard let self, self.session == .idle else { return }
            self.indicator.model.draft = word
            self.sendWritten()
        }
        indicator.model.onApprove = { [weak self] turn, id, answer in self?.approve(turn: turn, id: id, answer: answer) }
        indicator.model.onType = { [weak self] in self?.indicator.startTyping() }
        AskVeu.onContinue = { [weak self] past in
            guard let self, self.session == .idle, !past.turns.isEmpty else { return }
            self.conversation = past
            self.askedAboutSelection = false
            self.canEdit = false
            self.selection = nil
            _ = self.backToAnswer()
            self.indicator.startTyping()
        }
        hotkey.onPress = { [weak self] in self?.pressed($0) }
        hotkey.onRelease = { [weak self] in self?.released($0) }
        hotkey.onCancel = { [weak self] in self?.cancelled(escape: $0) }
        micKey.onPress = { [weak self] in
            if let self, let action = Action(rawValue: self.prefs.micKey) { self.pressed(action) }
        }
        micKey.onRelease = { [weak self] in
            if let self, let action = Action(rawValue: self.prefs.micKey) { self.released(action) }
        }
        micKeySub = prefs.$micKey.map { Action(rawValue: $0) != nil }.removeDuplicates()
            .sink { [weak self] in self?.micKey.set($0) }

        let settings = SettingsWindowController.shared.state
        settings.onDownloadModel = { [weak self] in self?.downloadModel() }
        settings.onTranscribeAgain = { [weak self] in self?.transcribeAgain($0) }

        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.willSleep() }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.didWake() }
        SpeakerMute.recoverAfterCrash()
        prepareSpeakerHandling()
        speakerSub = prefs.$speakerMode.dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async { if self?.session == .idle { self?.prepareSpeakerHandling() } }
            }
        ModelManager.shared.reuseExistingCopy()
        if ModelManager.shared.isReady {
            loadModelIfNeeded()
            scheduleIdleUnload()
            recoverUnfinishedLectures()
        } else {
            status = L("Needs the speech model")
        }
        Alarms.shared.start()
        AssistantAlarms.shared.start()
        PhoneInbox.shared.onRecording = { [weak self] _, _ in self?.transcribeFromPhone() }
        phoneSub = prefs.$phoneInbox.removeDuplicates().sink { PhoneInbox.shared.set($0) }
        startHotkeyWhenAllowed()
        // The first time Veu runs from an Applications folder it opens at login by itself, so
        // dictation works after a restart (macOS shows a notice; turn it off in Settings › General).
        if !UserDefaults.standard.bool(forKey: "loginItemSetUp"), Bundle.main.bundlePath.contains("/Applications/") {
            UserDefaults.standard.set(true, forKey: "loginItemSetUp")
            if !prefs.openAtLogin { prefs.openAtLogin = true }
            Log.write("open at login turned on (first run)")
        }
        settings.refresh()
        if !(AXIsProcessTrusted() && ModelManager.shared.isReady
             && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) {
            SettingsWindowController.shared.show(tab: .setup)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        micKey.set(false)  // the key goes back to macOS
        _ = stopRecording()
        whisper.unload(wait: true)
    }

    // MARK: Setup

    private func startHotkeyWhenAllowed() {
        if AXIsProcessTrusted(), hotkey.start() { return }
        status = L("Needs Accessibility permission")
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted(), self.hotkey.start() else { return }
            timer.invalidate()
            self.status = ModelManager.shared.isReady ? L("Ready") : L("Needs the speech model")
            SettingsWindowController.shared.state.refresh()
        }
    }

    private func downloadModel() {
        let state = SettingsWindowController.shared.state
        state.downloadError = nil
        state.downloadProgress = 0
        status = L("Downloading speech model…")
        ModelManager.shared.download(progress: { state.downloadProgress = $0 }) { [weak self] error in
            state.downloadProgress = nil
            state.downloadError = error.map { Lf("Download failed: %@", $0.localizedDescription) }
            state.refresh()
            if error == nil { self?.loadModelIfNeeded() } else { self?.status = L("Needs the speech model") }
        }
    }

    private func loadModelIfNeeded() {
        guard !whisper.isLoadedOrLoading, ModelManager.shared.isReady else { return }
        status = L("Loading speech model…")
        whisper.load(path: Settings.modelURL.path) { [weak self] ok in
            self?.status = ok ? L("Ready") : L("Speech model failed to load")
        }
    }

    /// Frees the model after the chosen idle time; the next dictation reloads it while you speak.
    private func scheduleIdleUnload() {
        idleUnload?.cancel()
        let testSeconds = UserDefaults.standard.object(forKey: "idleUnloadSeconds") as? Double
        guard testSeconds != nil || prefs.idleMinutes > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session == .idle, !self.recovering, SettingsWindowController.shared.state.redoing == nil else { return }
            self.whisper.unload()
            self.status = L("Ready (resting to save memory)")
        }
        idleUnload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (testSeconds ?? Double(prefs.idleMinutes * 60)), execute: work)
    }

    // MARK: Keys

    private func pressed(_ action: Action) {
        switch action {
        case .handsFree:
            if session == .recording(.handsFree) { finish() } else { start(.handsFree) }
        case .lecture:
            if lecture != nil { stopLecture() } else { startLecture() }
        case .dictate, .ask:
            start(action)
        }
    }

    private func released(_ action: Action) {
        if !action.isToggle, session == .recording(action) { finish() }
    }

    private func cancelled(escape: Bool) {
        if escape, session == .idle, indicator.isShowingCard { return indicator.hide() }
        guard case .recording(let action) = session, action != .lecture else { return }  // Esc never throws a lecture away
        // Fn + Shift + arrow is a text-selection shortcut: if a key follows right after
        // starting hands-free, that's what you meant, so quietly stop.
        if action == .handsFree, !escape, Date().timeIntervalSince(startedAt) > 0.8 { return }
        _ = stopRecording()
        session = .idle
        statusItem.button?.image = MenuIcon.image(recording: false)
        scheduleIdleUnload()
        if action == .ask, backToAnswer() { return }
        if escape { indicator.flash(L("Cancelled"), seconds: 0.9) } else { indicator.hide() }
    }

    // MARK: Recording

    /// Stops the microphone, the live text and the speaker mute. Returns what was recorded.
    private func stopRecording() -> [Float] {
        previewTimer?.invalidate()
        previewTimer = nil
        warmTimer?.invalidate()
        warmTimer = nil
        whisper.stopPreview()
        SpeakerMute.restore()
        return recorder.stop()
    }

    /// "Keep playing" has echo cancellation ready only while something plays (and 20 s more). Never all the time, and never while
    /// another app uses the microphone: just by being ready it makes every other microphone on the Mac almost silent
    /// (2026-12-03: 20-40 dB quieter). Setting it up also makes macOS restart every app's sound for a split second.
    private func prepareSpeakerHandling() {
        speakerCheck?.invalidate()
        checkSpeakers()
        speakerCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkSpeakers() }
    }

    private var speakerCheck: Timer?
    private var lastPlaying = Date.distantPast

    private func checkSpeakers() {
        guard session == .idle else { return }
        let playing = SpeakerMute.somethingIsPlaying()
        if playing { lastPlaying = Date() }
        if prefs.speakerMode == .keepPlaying {
            if SpeakerMute.microphoneInUse() || Date().timeIntervalSince(lastPlaying) > 20 {
                if recorder.hasPreparedEcho { recorder.dropEchoCancellation() }
            } else if playing, SpeakerMute.outputIsSpeaker {
                recorder.prepareEchoCancellation()
            }
        } else if !playing {
            recorder.dropEchoCancellation()
            speakerCheck?.invalidate()
            speakerCheck = nil
        }
    }

    private var previewTimer: Timer?
    private var warmTimer: Timer?
    /// Learns from your corrections right after a dictation.
    private let corrections = CorrectionWatcher()
    private var suggestedWord: (String, String)?
    private var speakerSub: AnyCancellable?
    /// Decided by the first previews so later ones don't detect the language every time.
    private var previewLanguage: String?

    private func startLivePreview() {
        previewLanguage = prefs.language == "auto" ? nil : prefs.language
        previewTimer?.invalidate()
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.previewTick() }
    }

    /// Every 0.6 s: a quick look at the last 20 s of audio, shown in the notch.
    private func previewTick() {
        guard case .recording(let action) = session, action != .lecture, !recorder.paused,
              !whisper.previewBusy, whisper.isLoadedOrLoading else { return }
        let audio = recorder.snapshot(lastSeconds: 20)
        guard audio.count >= 12_000, AudioRecorder.rms(audio) > 0.003 else { return }
        whisper.preview(samples: audio + [Float](repeating: 0, count: 4000), language: previewLanguage ?? "auto",
                        candidates: prefs.autoLanguages, prompt: prefs.whisperPrompt) { [weak self] text, used in
            guard let self, case .recording = self.session else { return }
            if self.previewLanguage == nil, audio.count >= 32_000 { self.previewLanguage = used }
            let shown = self.prefs.applyFixes(TextCleaner.clean(text))
            if !shown.isEmpty { self.indicator.setLive(shown) }
        }
    }

    private func start(_ action: Action) {
        if lecture != nil {
            indicator.flash(L("A lecture is recording"))
            return
        }
        guard session == .idle else { return }
        guard ModelManager.shared.isReady else {
            SettingsWindowController.shared.show(tab: .setup)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            indicator.flash(L("Allow the microphone in Veu Settings"))
            SettingsWindowController.shared.show(tab: .setup)
            return
        }
        if action == .ask, askModel.isEmpty, !prefs.askOnline {
            indicator.flash(L("Ask Veu needs an AI model (Settings › AI)"), seconds: 2.4)
            return
        }
        // Something playing on the speakers? Keep it playing and cancel it, or mute it.
        let speakers = prefs.speakerMode != .off && SpeakerMute.outputIsSpeaker
        let keepPlaying = speakers && prefs.speakerMode == .keepPlaying && SpeakerMute.somethingIsPlaying()
        do {
            try recorder.start()
        } catch {
            indicator.flash(L("Microphone problem"))
            Log.write("mic start failed: \(error.localizedDescription)")
            return
        }
        session = .recording(action)
        startedAt = Date()
        corrections.stop()
        targetApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        targetTitle = Paster.frontWindowTitle()
        wasTyping = indicator.isTyping
        // (While you're writing in the card, the text selected in your app is the one from before.)
        if !(action == .ask && wasTyping) { selection = nil }
        if action == .ask, !wasTyping {
            canEdit = Paster.canEditHere()
            Paster.selectedText { [weak self] in self?.selection = $0 }
        }
        // Load the AI model while you speak (it leaves memory right after it answers).
        if action == .ask {
            AskVeu.warm(online: prefs.askOnline, model: askModel)  // a big model takes a few seconds to load: start now
        } else if !prefs.aiModel.isEmpty, prefs.style(for: targetApp, title: targetTitle) != .exact {
            Ollama.warm(prefs.aiModel)
            // Long dictations: keep it loaded until you stop (each warm-up lasts 30 s).
            let model = prefs.aiModel
            warmTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in Ollama.warm(model) }
        }
        idleUnload?.cancel()
        loadModelIfNeeded()  // if it was resting, it loads while you speak
        play("Tink")
        statusItem.button?.image = MenuIcon.image(recording: true)
        if action == .ask, !indicator.isShowingAnswer {  // (card open: a follow-up)
            conversation = Conversation()
            indicator.model.turns = []
        }
        indicator.model.pending = nil
        indicator.model.asking = action == .ask
        indicator.model.live = ""
        indicator.show(action == .ask ? .command : action == .handsFree ? .handsFree : .listening)
        if prefs.livePreview { startLivePreview() }
        // Echo cancellation was ready: already recording through it, and what's playing goes on. If not, mute this time:
        // setting it up now would stop the microphone while you talk. It's prepared a moment after something starts playing.
        if speakers, prefs.speakerMode == .mute || (keepPlaying && !recorder.isUsingEcho) {
            // After the start sound has played.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, case .recording = self.session else { return }
                SpeakerMute.muteIfSpeakers()
            }
        }
    }

    private func togglePause() {
        if let lecture {
            if lecture.paused { lecture.resume() } else { lecture.paused = true }
            indicator.lectureNote(nil)
            indicator.setPaused(lecture.paused)
            return
        }
        guard session == .recording(.handsFree) else { return }
        recorder.paused.toggle()
        indicator.setPaused(recorder.paused)
    }

    private func finish() {
        guard case .recording(let action) = session else { return }
        let samples = stopRecording()
        statusItem.button?.image = MenuIcon.image(recording: false)
        scheduleIdleUnload()
        if action != .handsFree, Date().timeIntervalSince(startedAt) < 0.35 {  // a tap, not a dictation
            session = .idle
            if action == .ask { return tappedAsk() }
            indicator.hide()
            return
        }
        play("Pop")
        if AudioRecorder.rms(samples) < 0.002 {
            session = .idle
            if action == .ask, backToAnswer(L("Didn't hear anything")) { return }
            indicator.flash(L("Didn't hear anything"))
            return
        }
        session = .writing
        indicator.show(.writing)
        if action == .ask {
            runAsk(samples)
        } else {
            runDictation(samples, style: prefs.style(for: targetApp, title: targetTitle))
        }
    }

    // MARK: Lectures

    @objc private func startLecture() {
        guard lecture == nil, session == .idle else { return }
        guard ModelManager.shared.isReady, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            SettingsWindowController.shared.show(tab: .setup)
            return
        }
        idleUnload?.cancel()
        loadModelIfNeeded()
        // A prepared echo cancellation would make the lecture's microphone record silence; once
        // freed, macOS needs ~2 s to give the normal microphone back.
        if recorder.hasPreparedEcho {
            recorder.dropEchoCancellation()
            session = .recording(.lecture)  // nothing else starts meanwhile
            indicator.flash(L("Starting the lecture…"), seconds: 2)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.session = .idle
                self?.startLecture()
            }
            return
        }
        do {
            let new = try LectureSession(whisper: whisper)
            try new.start()
            lecture = new
            continuing = nil
            if prefs.lectureContinueMinutes > 0, let last = lastLectureStop,
               Date().timeIntervalSince(last.at) < Double(prefs.lectureContinueMinutes) * 60,
               FileManager.default.fileExists(atPath: last.url.path) {
                continuing = (last.url, last.at)
            }
        } catch {
            indicator.flash(Lf("Couldn't start: %@", error.localizedDescription), seconds: 3)
            Log.write("lecture start failed: \(error.localizedDescription)")
            return
        }
        session = .recording(.lecture)
        play("Tink")
        statusItem.button?.image = MenuIcon.image(recording: true)
        indicator.show(.lecture)
        if let continuing {
            indicator.lectureNote(Lf("Continuing %@", continuing.url.deletingPathExtension().lastPathComponent))
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if self?.lecture != nil { self?.indicator.lectureNote(nil) }
            }
        }
    }

    @objc private func stopLecture() {
        guard let current = lecture else { return }
        lecture = nil
        session = .idle
        play("Pop")
        statusItem.button?.image = MenuIcon.image(recording: false)
        indicator.show(.writing)
        let stoppedAt = Date()
        let target = continuing
        continuing = nil
        current.stop { [weak self] url in
            guard let self else { return }
            func saved(_ lecture: URL) {
                self.lastLecture = lecture
                self.lastLectureStop = (lecture, stoppedAt)
                self.cardText = LectureSession.plainText(of: lecture)
                self.indicator.saved(lecture.deletingPathExtension().lastPathComponent)
                self.scheduleIdleUnload()
                self.transcribeFromPhone()  // whatever came in during the class
            }
            guard let target else { return saved(url) }
            // Started again soon after stopping: add this part to the end of that lecture.
            LectureSession.join(part: url, into: target.url, gapFrom: target.stoppedAt, gapTo: current.started) { ok in
                saved(ok ? target.url : url)
            }
        }
    }

    /// Settings › Lectures › Transcribe again.
    private func transcribeAgain(_ url: URL) {
        let state = SettingsWindowController.shared.state
        guard state.redoing == nil, ModelManager.shared.isReady else { return }
        guard lecture == nil else { return indicator.flash(L("A lecture is recording")) }
        state.redoing = url
        idleUnload?.cancel()
        loadModelIfNeeded()
        LectureSession.redo(transcript: url, whisper: whisper) { [weak self] ok in
            state.redoing = nil
            self?.scheduleIdleUnload()
            self?.transcribeFromPhone()
            guard self?.session == .idle else { return }
            if ok {
                self?.lastLecture = url
                self?.cardText = LectureSession.plainText(of: url)
                self?.indicator.saved(url.deletingPathExtension().lastPathComponent)
            } else {
                self?.indicator.flash(L("Couldn't transcribe it again; the old text is still there"), seconds: 3)
            }
        }
    }

    @objc private func togglePauseFromMenu() { togglePause() }

    /// Closing the lid: a lecture pauses (what's recorded is transcribed first); a short
    /// dictation is cancelled so nothing gets typed somewhere unexpected after waking.
    private func willSleep() {
        if let lecture {
            lecture.willSleep()
            indicator.setPaused(true)
        } else if case .recording = session {
            _ = stopRecording()
            session = .idle
            statusItem.button?.image = MenuIcon.image(recording: false)
            indicator.hide()
        }
    }

    /// Opening the lid: the lecture stays paused and asks what to do, so it never records
    /// by itself somewhere else (say, at home after class).
    private func didWake() {
        guard let lecture else { return }
        lecture.didWake()
        indicator.show(.lecture)
        indicator.setPaused(true)
        indicator.lectureNote(L("Paused while the Mac slept"))
        play("Tink")
    }

    /// Finishes lectures that were interrupted (Veu quit or crashed) from their saved audio.
    private func recoverUnfinishedLectures() { recover(LectureSession.unfinished(in: prefs.lectureFolderURL)) }

    /// Recordings from the phone, when nothing else is being recorded or transcribed. (Never the lecture recording right now.)
    private func transcribeFromPhone() {
        guard lecture == nil, !recovering, SettingsWindowController.shared.state.redoing == nil, ModelManager.shared.isReady else { return }
        recover(LectureSession.unfinished(in: prefs.lectureFolderURL).filter {
            !recoveryTried.contains($0.transcript) && (try? String(contentsOf: $0.transcript, encoding: .utf8))?.contains(LectureSession.phoneMark) == true
        })
    }

    private func recover(_ found: [(transcript: URL, audio: URL)]) {
        var queue = found
        guard !queue.isEmpty, !recovering else { return }
        recovering = true
        loadModelIfNeeded()
        func next() {
            guard !queue.isEmpty else {
                recovering = false
                scheduleIdleUnload()
                return
            }
            let item = queue.removeFirst()
            recoveryTried.insert(item.transcript)
            idleUnload?.cancel()
            LectureSession.recover(transcript: item.transcript, audio: item.audio, whisper: whisper) { [weak self] url in
                self?.lastLecture = url
                self?.cardText = LectureSession.plainText(of: url)
                let name = url.deletingPathExtension().lastPathComponent
                let fromPhone = (try? String(contentsOf: url, encoding: .utf8))?.contains(LectureSession.phoneMark) == true
                if self?.session == .idle { self?.indicator.saved(fromPhone ? name : Lf("Recovered: %@", name)) }
                next()
                self?.transcribeFromPhone()  // another one may have come in meanwhile
            }
        }
        next()
    }

    @objc private func discardLecture() {
        guard let current = lecture else { return }
        let alert = NSAlert()
        alert.messageText = L("Throw away this lecture recording?")
        alert.informativeText = L("The audio and the transcript so far will be deleted.")
        alert.addButton(withTitle: L("Throw Away"))
        alert.addButton(withTitle: L("Keep Recording"))
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        lecture = nil
        current.discard()
        session = .idle
        statusItem.button?.image = MenuIcon.image(recording: false)
        indicator.flash(L("Lecture thrown away"))
        scheduleIdleUnload()
    }

    @objc private func openLectures() { NSWorkspace.shared.open(prefs.lectureFolderURL) }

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
            var basic = self.prefs.applyFixes(TextCleaner.clean(raw, removeFillers: self.prefs.removeFillers),
                                              .confidence(self.whisper.lastWords))
            if style != .exact { basic = TextCleaner.applyBreakWords(basic) }  // "nova línia", "punt i a part"
            let model = self.prefs.aiModel
            if !model.isEmpty, style != .exact, basic.split(separator: " ").count >= 3 {
                Ollama.clean(basic, style: style, model: model) { ai in
                    // The AI may add paragraphs, but must not lose the line breaks you asked for.
                    let breaks = { (s: String) in s.filter { $0 == "\n" }.count }
                    self.deliver(breaks(ai) >= breaks(basic) ? self.prefs.applyFixes(ai, .alwaysOnly) : basic, style: style)
                }
            } else {
                self.deliver(basic, style: style)
            }
        }
    }

    private func deliver(_ text: String, style: WritingStyle, smartSpace: Bool? = nil) {
        session = .idle
        indicator.hide()
        var final = style == .casual ? TextCleaner.dropFinalFullStop(text) : text
        if style == .proper, prefs.letterLayout { final = TextCleaner.letterLayout(final) }
        guard !final.isEmpty else {
            indicator.flash(L("Didn't catch that"))
            return
        }
        lastText = final
        prefs.addHistory(final)
        Paster.paste(final, smartSpace: smartSpace ?? prefs.smartSpace) { [weak self] landed in
            if landed { self?.corrections.watch(pasted: final) }  // learn from your fixes
            // No text box took it (e.g. you were on the desktop): show it with a Copy button.
            if !landed {
                self?.cardText = final
                self?.indicator.offer(final)
            }
        }
    }

    /// The model Ask Veu uses: the bigger one from Settings, or the small one if none is set.
    private var askModel: String { prefs.askModel.isEmpty ? prefs.aiModel : prefs.askModel }

    /// The conversation in the notch. Asking again while its card is open adds to it.
    private var conversation = Conversation()
    private var askedAboutSelection = false
    /// The cursor was in a text box you can write in.
    private var canEdit = false
    /// The card had the keyboard when the keys went down.
    private var wasTyping = false

    /// A quick tap of the Ask keys: write instead of talking. Tap again to close.
    private func tappedAsk() {
        if wasTyping, indicator.model.draft.isEmpty { return indicator.hide() }
        write()
    }

    /// Opens the card's text box (with the conversation, if one is open).
    private func write() {
        if !backToAnswer() {
            indicator.model.asking = false
            indicator.model.pending = nil
            indicator.model.turns = []
            indicator.model.askKeys = askKeys
            indicator.show(.answer("", canReplace: false))
        }
        indicator.startTyping()
    }

    /// From the menu-bar icon.
    @objc private func writeToVeu() {
        guard session == .idle, lecture == nil else { return }
        guard prefs.askOnline || !askModel.isEmpty else { return SettingsWindowController.shared.show(tab: .ai) }
        if !indicator.isShowingAnswer { conversation = Conversation(); selection = nil; canEdit = Paster.canEditHere() }
        // (After the menu has closed and given the keyboard back.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.write() }
    }

    private func sendWritten() {
        let question = indicator.model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard session == .idle, !question.isEmpty else { return }
        session = .writing
        indicator.model.draft = ""
        indicator.model.asking = true
        ask(question, written: true)
    }

    private var askKeys: String { prefs.shortcuts[.ask].map { $0.isOff ? "" : $0.symbols } ?? "" }

    /// Shows the conversation's card again (after a cancelled or failed follow-up, or to continue an
    /// old one). False if there's nothing to show.
    private func backToAnswer(_ note: String? = nil) -> Bool {
        guard let last = conversation.turns.last else { return false }
        indicator.model.asking = false
        indicator.model.pending = nil
        indicator.model.turns = conversation.turns
        indicator.model.askKeys = askKeys
        indicator.model.answerSource = note ?? AskVeu.source(last)
        cardText = last.answer
        indicator.model.pasteTitle = askedAboutSelection ? L("Replace") : L("Insert")
        indicator.show(.answer(last.answer, canReplace: askedAboutSelection || canEdit))
        return true
    }

    /// Ask Veu: a spoken question (or a request about the selected text), answered in the notch.
    private func runAsk(_ samples: [Float]) {
        transcribe(samples) { [weak self] raw in
            guard let self else { return }
            let question = TextCleaner.clean(raw)
            guard !question.isEmpty else {
                self.session = .idle
                if !self.backToAnswer(L("Didn't catch that")) { self.indicator.flash(L("Didn't catch that")) }
                return
            }
            self.ask(question, written: false)
        }
    }

    /// Sends a spoken or written question and shows the answer in the card.
    private func ask(_ question: String, written: Bool) {
        let earlier = self.conversation.turns
        let selected = self.selection
        // The same text is usually still selected for a follow-up: the model already has it.
        let isNew = selected != earlier.last(where: { $0.selection != nil })?.selection
        self.indicator.model.pending = question
        self.indicator.show(.writing)
        AskVeu.answer(question, selection: isNew ? selected : nil, earlier: earlier,
                      online: self.prefs.askOnline, canSee: self.prefs.askSeesScreen,
                      assistant: self.prefs.assistant, acts: self.prefs.askActs,
                      model: self.askModel, small: self.prefs.aiModel, server: self.prefs.askServer,
                      wait: { [weak self] note in if self?.indicator.model.pending == question { self?.indicator.model.waitNote = note } }) { answer, source in
            self.session = .idle
            self.scheduleIdleUnload()
            guard let answer else {
                if written {  // your text comes back, to try again
                    self.write()
                    self.indicator.model.draft = question
                    self.indicator.model.answerSource = L("The AI model didn't answer")
                } else if !self.backToAnswer(L("The AI model didn't answer")) {
                    self.indicator.flash(L("The AI model didn't answer"), seconds: 2)
                }
                return
            }
            let split = Ollama.splitChange(answer), yesNo = Ollama.splitYesNo(split.text)
            let reply = (text: yesNo.text, change: split.change)
            // A translation of the selected text is always a new version of it, marked or not.
            let change = selected != nil && (reply.change || Ollama.translationTarget(in: question) != nil)
            self.conversation.turns.append(AskTurn(question: question, selection: isNew ? selected : nil,
                                                   answer: reply.text, online: source.online, change: change,
                                                   sawScreen: source.sawScreen, assistant: source.assistant,
                                                   approvals: source.approvals.isEmpty ? nil : source.approvals, warning: source.warning,
                                                   yesNo: yesNo.yesNo && !change && source.approvals.isEmpty ? true : nil))
            if self.prefs.keepConversations { ConversationStore.shared.save(self.conversation) }
            self.askedAboutSelection = selected != nil
            let showCard = {
                _ = self.backToAnswer()
                if written { self.indicator.startTyping() }  // go on writing
            }
            if change, let selected, self.canEdit, self.prefs.askReplaces {
                self.changeInPlace(selected, to: reply.text, otherwise: showCard)
            } else {
                showCard()
            }
        }
    }

    /// Your yes or no to something your assistant asked about (the first answer wins: Telegram may have been first).
    private func approve(turn: UUID, id: Int, answer: Approval.Answer) {
        guard let assistant = prefs.assistant else { return }
        func update(_ change: (inout Approval) -> Void) {
            guard let t = conversation.turns.firstIndex(where: { $0.id == turn }),
                  let a = conversation.turns[t].approvals?.firstIndex(where: { $0.id == id }) else { return }
            change(&conversation.turns[t].approvals![a])
            if indicator.isShowingAnswer { indicator.model.turns = conversation.turns }
        }
        update { $0.sending = true }
        assistant.approve(id, answer: answer) { [weak self] reply in
            guard let self else { return }
            update { $0.sending = nil; $0.outcome = reply }
            if reply == nil {
                self.indicator.model.answerSource = Lf("%@ didn't answer. Try again.", assistant.name)
                return
            }
            if self.prefs.keepConversations { ConversationStore.shared.save(self.conversation) }
            // "Change it first": the assistant asks what to change; the box is ready for your answer (or hold the keys and say it).
            if answer == .edit, self.indicator.isShowingAnswer, self.session == .idle { self.indicator.startTyping() }
        }
    }

    /// Puts the new text where the old one is selected, if it still is. `otherwise` shows the card.
    private func changeInPlace(_ old: String, to new: String, otherwise: @escaping () -> Void) {
        indicator.hide()
        cardText = new
        // Once the notch is gone, your app has the keyboard again (you may have been writing in the card).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.session == .idle, Paster.canEditHere() else { return otherwise() }
            Paster.selectedText { now in
                guard now == old else { return otherwise() }  // you moved on: don't touch anything
                // Keep the spaces and line breaks around it.
                let start = old.prefix { $0.isWhitespace }, end = old.reversed().prefix { $0.isWhitespace }.reversed()
                let text = start.count == old.count ? new : String(start) + new + String(end)
                Paster.paste(text, smartSpace: false) { landed in
                    if landed { self.indicator.flash(L("Changed. ⌘Z undoes it"), seconds: 1.8) } else { otherwise() }
                }
            }
        }
    }

    /// Test hook: `open "veu://transcribe?file=/path/to.wav"` runs a file through the same steps
    /// as a real dictation (style of the frontmost app) and pastes the result where the cursor is.
    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let comps = URLComponents(string: string) else { return }
        if comps.host == "settings" {  // veu://settings/words — safe: only shows the window
            let tab = SettingsTab(rawValue: comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            return SettingsWindowController.shared.show(tab: tab)
        }
        // Everything below records or types, so a web page must never be able to trigger it.
        // Developers turn it on with: defaults write local.veu.app testHooks -bool true
        guard UserDefaults.standard.bool(forKey: "testHooks") else {
            Log.write("ignored \(comps.host ?? "?") link: test hooks are off")
            return
        }
        if comps.host == "lecture" {  // veu://lecture/start, /stop, /sleep, /wake, /resume
            switch comps.path {
            case "/stop": return stopLecture()
            case "/sleep": return willSleep()      // pretend the lid closed
            case "/wake": return didWake()         // pretend the lid opened
            case "/resume": return togglePause()
            default: return startLecture()
            }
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
        let head = NSMenuItem(title: Lf("Veu: %@", status), action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for action in Action.allCases {
            if let combo = prefs.shortcuts[action], !combo.isOff {
                menu.addItem(disabled("\(action.title.components(separatedBy: " (").first ?? ""):  \(combo.symbols)"))
            }
        }
        menu.addItem(.separator())

        let langItem = NSMenuItem(title: L("Language"), action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        let auto = NSMenuItem(title: Lf("Detect (%@)", prefs.autoLanguages.map(Languages.name).joined(separator: ", ")),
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

        if let lecture {
            let mins = Int(lecture.recordedSeconds / 60)
            menu.addItem(item(Lf("Stop lecture (%lld min) and save", mins), #selector(stopLecture)))
            menu.addItem(item(lecture.paused ? L("Resume lecture") : L("Pause lecture"), #selector(togglePauseFromMenu)))
            menu.addItem(item(L("Throw away this lecture…"), #selector(discardLecture)))
        } else {
            menu.addItem(item(L("Record a lecture"), #selector(startLecture)))
        }
        menu.addItem(item(L("Open lectures folder"), #selector(openLectures)))
        menu.addItem(.separator())

        let alarms = Alarms.shared.all
        if !alarms.isEmpty {
            let alarmItem = NSMenuItem(title: Lf("Alarms (%lld)", alarms.count), action: nil, keyEquivalent: "")
            let alarmMenu = NSMenu()
            alarmMenu.addItem(disabled(L("Click one to remove it")))
            for alarm in alarms {
                let time = alarm.at.formatted(Calendar.current.isDateInToday(alarm.at) ? .dateTime.hour().minute() : .dateTime.weekday().day().month().hour().minute())
                let it = item("\(time)   \(alarm.label)", #selector(removeAlarm(_:)))
                it.representedObject = alarm.id
                alarmMenu.addItem(it)
            }
            alarmItem.submenu = alarmMenu
            menu.addItem(alarmItem)
        }

        let recentItem = NSMenuItem(title: L("Recent"), action: nil, keyEquivalent: "")
        let recentMenu = NSMenu()
        if prefs.history.isEmpty {
            recentMenu.addItem(disabled(prefs.keepHistory ? L("Nothing yet") : L("History is off (Settings › General)")))
        } else {
            recentMenu.addItem(disabled(L("Click one to copy it")))
            let timeF = DateFormatter()
            timeF.dateFormat = Calendar.current.isDateInToday(prefs.history[0].date) ? "HH:mm" : "d MMM HH:mm"
            for entry in prefs.history {
                let preview = entry.text.count > 60 ? String(entry.text.prefix(60)) + "…" : entry.text
                let it = item("\(timeF.string(from: entry.date))   \(preview)", #selector(copyHistory(_:)))
                it.representedObject = entry.text
                it.toolTip = entry.text
                recentMenu.addItem(it)
            }
            recentMenu.addItem(.separator())
            recentMenu.addItem(item(L("Clear recent"), #selector(clearHistory)))
        }
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        let again = item(L("Paste last dictation again"), #selector(pasteLast))
        again.isEnabled = !lastText.isEmpty
        menu.addItem(again)
        let copy = item(L("Copy last dictation"), #selector(copyLast))
        copy.isEnabled = !lastText.isEmpty
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(item(L("Write to Veu…"), #selector(writeToVeu)))
        menu.addItem(item(L("Conversations…"), #selector(openConversations)))
        let settings = item(L("Settings…"), #selector(openSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: L("Quit Veu"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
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
    @objc private func removeAlarm(_ sender: NSMenuItem) {
        Alarms.shared.remove(Alarms.shared.all.filter { $0.id == sender.representedObject as? UUID })
    }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func openConversations() { SettingsWindowController.shared.show(tab: .conversations) }
    @objc private func copyLast() { Paster.copy(lastText) }
    @objc private func copyHistory(_ sender: NSMenuItem) {
        Paster.copy(sender.representedObject as? String ?? "")
        indicator.flash(L("Copied"), seconds: 0.9)
    }
    @objc private func clearHistory() { prefs.clearHistory() }
    @objc private func pasteLast() {
        // Wait for the menu to close and focus to return to your app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Paster.paste(self.lastText) }
    }

    private func play(_ sound: String) {
        guard prefs.sounds else { return }
        NSSound(named: NSSound.Name(sound))?.play()
    }
}

// A test option that wasn't recognised (a typo, a value that isn't a number…) must never start a second Veu: it would run
// with default settings and give the microphone key back to macOS (Dec 8: that happened during tests).
if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
    print("Not a Veu test option, or its value is wrong: \(unknown). Nothing started.")
    exit(2)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
