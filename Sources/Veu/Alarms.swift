import AppKit
import SwiftUI

struct Alarm: Codable, Identifiable, Equatable {
    var id = UUID()
    var at: Date
    var label: String
}

/// Alarms and timers you ask Veu for. They ring on this Mac, with a card under the notch, and survive closing Veu.
final class Alarms {
    static let shared = Alarms()
    /// A sleeping Mac can't ring, so Veu keeps it from falling asleep by itself when an alarm is this near. (Closing the lid still does it.)
    static let keepsAwake: TimeInterval = 3 * 3600
    private static let snoozeMinutes = 5.0

    private(set) var all: [Alarm] = []
    private(set) var ringing: [Alarm] = []
    /// Tests: nothing is saved and nothing sounds.
    var test = false
    private var timer: Timer?
    private var bell: Timer?
    private var awake: NSObjectProtocol?
    private var panel: NSPanel?
    private static let key = "alarms"

    func start() {
        all = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Alarm].self, from: $0) } ?? []
        // Timers stand still while the Mac sleeps, and the clock can change when you travel.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.check() }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in self?.check() }
        check()
    }

    /// The same alarm twice stays one.
    func add(at: Date, label: String) {
        guard !all.contains(where: { abs($0.at.timeIntervalSince(at)) < 1 && $0.label == label }) else { return }
        all = (all + [Alarm(at: at, label: label)]).sorted { $0.at < $1.at }
        save()
        check()
    }

    func remove(_ gone: [Alarm]) {
        all.removeAll { gone.contains($0) }
        save()
        check()
    }

    private func save() {
        guard !test else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key)
    }

    /// Rings what's due and waits for the next one.
    private func check() {
        timer?.invalidate()
        timer = nil
        let due = all.filter { $0.at.timeIntervalSinceNow <= 0.05 }
        if !due.isEmpty {
            all.removeAll { due.contains($0) }
            save()
            ring(due)
        }
        let wait = all.first?.at.timeIntervalSinceNow
        let near = wait.map { $0 <= Self.keepsAwake } ?? false
        if near, awake == nil, !test {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "An alarm is set")
        } else if !near, let held = awake {
            ProcessInfo.processInfo.endActivity(held)
            awake = nil
        }
        guard let wait else { return }
        let next = Timer(timeInterval: max(0.05, near ? wait : wait - Self.keepsAwake), repeats: false) { [weak self] _ in self?.check() }
        next.tolerance = 0
        RunLoop.main.add(next, forMode: .common)  // also while a menu is open
        timer = next
    }

    private func ring(_ due: [Alarm]) {
        ringing += due
        // Found late (the Mac slept through it): one sound, not a minute of ringing for something that has passed.
        let late = due.allSatisfy { $0.at.timeIntervalSinceNow < -120 }
        Log.write("alarm: \(late ? "found late" : "ringing")")
        showCard()
        sound()
        guard !late else { return }
        bell?.invalidate()
        var left = 40  // a minute; the card stays until you close it
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] t in
            left -= 1
            if left <= 0 { t.invalidate() } else { self?.sound() }
        }
        RunLoop.main.add(t, forMode: .common)
        bell = t
    }

    private func sound() {
        guard !test else { return }
        let s = NSSound(named: "Glass")?.copy() as? NSSound
        s?.play()
    }

    func stop() {
        bell?.invalidate()
        bell = nil
        ringing = []
        panel?.orderOut(nil)
        panel = nil
    }

    func snooze() {
        let again = ringing
        stop()
        for a in again { add(at: Date().addingTimeInterval(Self.snoozeMinutes * 60), label: a.label) }
    }

    private func showCard() {
        panel?.orderOut(nil)
        let view = AlarmCard(alarms: ringing, stop: { [weak self] in self?.stop() }, snooze: { [weak self] in self?.snooze() })
        let host = ClickThroughHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let p = NSPanel(contentRect: NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 12, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = .screenSaver  // also over full-screen apps
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.orderFrontRegardless()
        panel = p
    }

    /// For the test.
    var cardView: NSView? { panel?.contentView }
}

struct AlarmCard: View {
    let alarms: [Alarm]
    let stop: () -> Void
    let snooze: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "bell.fill").font(.system(size: 28)).foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(alarms) { a in
                    Text(a.at, format: .dateTime.hour().minute()).font(.title2.weight(.semibold).monospacedDigit())
                    if !a.label.isEmpty { Text(a.label).font(.body).foregroundStyle(.white.opacity(0.85)).lineLimit(3) }
                }
            }
            .frame(minWidth: 120, maxWidth: 280, alignment: .leading)
            VStack(spacing: 8) {
                Button(action: stop) { Text("Stop").frame(width: 120, height: 34).background(.red, in: Capsule()) }
                Button(action: snooze) { Text("5 more minutes").frame(width: 120, height: 34).background(.white.opacity(0.18), in: Capsule()) }
            }
            .buttonStyle(.plain).font(.callout.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(.black, in: RoundedRectangle(cornerRadius: 24))
        .fixedSize()
    }
}

/// What Ask Veu may do on this Mac, if you allow it (Settings › AI). Only these: nothing that deletes, sends or changes files.
enum MacTools {
    static let setAlarm = "set_alarm", cancelAlarm = "cancel_alarm", openApp = "open_app"

    static var all: [AskTool] { [
        AskTool(name: setAlarm, description: "Set one alarm or timer that rings on this Mac. Call it once for each alarm.",
                properties: ["time": ["type": "string", "description": "Local date and time, YYYY-MM-DDTHH:MM. Leave it out for a timer"],
                             "in_minutes": ["type": "number", "description": "For a timer: minutes from now (0.5 is 30 seconds). Leave it out if you give a time"],
                             "label": ["type": "string", "description": "What it's for, in a few words and in the user's language. Empty if they didn't say"]],
                required: ["label"]) { args, done in
            DispatchQueue.main.async { done(.forModel(set(args))) }
        },
        AskTool(name: cancelAlarm, description: "Cancel an alarm or timer that is set on this Mac.",
                properties: ["number": ["type": "string", "description": "Its number in the list of alarms, or \"all\""]], required: ["number"]) { args, done in
            let which = "\(args["number"] ?? "")".lowercased()
            DispatchQueue.main.async {
                let now = Alarms.shared.all
                let gone = which == "all" ? now : Int(which).flatMap { now.indices.contains($0 - 1) ? [now[$0 - 1]] : nil } ?? []
                Alarms.shared.remove(gone)
                done(.forModel(gone.isEmpty ? "Nothing was cancelled: there's no such alarm." : "Cancelled: \(list(gone))"))
            }
        },
        AskTool(name: openApp, description: "Open an app that is installed on this Mac.",
                properties: ["name": ["type": "string", "description": "The app's name"]], required: ["name"]) { args, done in
            let name = args["name"] as? String ?? ""
            guard let app = find(name) else { return done(.forModel("There's no app called \(name) on this Mac. Nothing was opened.")) }
            if Alarms.shared.test { return done(.forModel("Opened \(app.deletingPathExtension().lastPathComponent).")) }
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
                done(.forModel(error == nil ? "Opened \(app.deletingPathExtension().lastPathComponent)." : "It couldn't be opened."))
            }
        },
    ] }

    /// For the system prompt. Main thread.
    static func rules(hasAssistant: String?) -> String {
        let now = Alarms.shared.all
        return """

            On this Mac you can set alarms and timers (\(setAlarm)), cancel them (\(cancelAlarm)) and open apps (\(openApp)). \
            Alarms set now: \(now.isEmpty ? "none" : list(now)).
            Never say an alarm is set or cancelled unless the tool said so. Say the time it will ring. It can't repeat: say so if they want that. \
            Write times in digits (8:30). Catalan counts quarters towards the NEXT hour: "un quart de nou" = 8:15, "dos quarts de nou" = 8:30, \
            "tres quarts de nou" = 8:45, "mig quart de nou" = 8:07, "dos quarts i cinc de nou" = 8:35, "un quart d'una" = 12:15. \
            A time without morning or afternoon is the next one that comes, unless the conversation says otherwise. \
            \(hasAssistant.map { """
            "Alarm", "timer" and "on my computer" mean this Mac. "Remind me" means a reminder from \($0), unless they say alarm. \
            Never do both for the same thing. If you need something from \($0) first (when a meeting is), ask \($0) only for that, with show_as_is false, \
            and then set the alarm yourself.
            """ } ?? "\"Remind me\" is an alarm too.")
            """
    }

    private static func list(_ alarms: [Alarm]) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM HH:mm:ss"
        return alarms.enumerated().map { "\($0 + 1)) \(f.string(from: $1.at))\($1.label.isEmpty ? "" : " \"\($1.label)\"")" }.joined(separator: "; ")
    }

    static func set(_ args: [String: Any], now: Date = Date()) -> String {
        let label = String((args["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let at: Date
        if let text = args["time"] as? String, !text.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            guard let time = f.date(from: String(text.prefix(16))) else { return "Not set: the time must look like 2026-12-03T13:45." }
            at = time
        } else if let minutes = (args["in_minutes"] as? NSNumber)?.doubleValue ?? (args["in_minutes"] as? String).flatMap(Double.init), minutes > 0 {
            at = now.addingTimeInterval(minutes * 60)
        } else {
            return "Not set: give a time or in_minutes."
        }
        let wait = at.timeIntervalSince(now)
        guard wait > 0 else { return "Not set: \(args["time"] ?? "that time") has already passed. Ask the user which time they mean." }
        guard wait < 370 * 86_400 else { return "Not set: that's more than a year away." }
        Alarms.shared.add(at: at, label: label)
        var said = "Set: \(list([Alarm(at: at, label: label)]).dropFirst(3)), in \(Int((wait / 60).rounded())) min."
        if wait > Alarms.keepsAwake { said += " Tell the user, briefly: it only rings if the Mac is awake then." }
        else if wait > 1200 { said += " Tell the user, briefly: it won't ring with the lid closed." }
        if SpeakerMute.outputIsSilent { said += " Tell the user: the Mac's sound is off now, so the alarm would only be seen, not heard." }
        return said
    }

    /// By the name in the Finder, in any language, with or without accents.
    static func find(_ name: String) -> URL? {
        func plain(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        }
        let wanted = plain(name), files = FileManager.default
        guard !wanted.isEmpty else { return nil }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var apps = folders.flatMap { folder in
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder + "/" + $0) }
        }
        apps.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        let named = apps.map { (url: $0, names: [plain($0.lastPathComponent), plain(files.displayName(atPath: $0.path))]) }
        return named.first { $0.names.contains(wanted) }?.url
            ?? named.filter { $0.names.contains { $0.hasPrefix(wanted + " ") || $0.hasSuffix(" " + wanted) } }.min { $0.names[0].count < $1.names[0].count }?.url
    }
}
