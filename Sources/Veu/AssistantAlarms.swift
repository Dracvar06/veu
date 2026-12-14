import AppKit

/// Alarms your own assistant sets for this Mac (Settings › AI, off by default). Veu asks for them; the assistant never
/// connects to the Mac. One request waits at the assistant for up to 4 minutes (`GET .../acts?device=mac&wait=240`) and
/// comes back as soon as there's something, so an alarm arrives within seconds and nothing runs in between.
///
/// For each: claim it (`POST .../acts/claim`), check it, set it, say how it went (`POST .../acts/done`). Veu also tells the
/// assistant about alarms set here by voice (`POST .../acts/note`), so asking it "which alarms do I have?" knows them.
/// The README has the whole contract.
final class AssistantAlarms {
    static let shared = AssistantAlarms()
    static let device = "mac"
    /// How long one request waits at the assistant.
    static let wait = 240
    /// Further than this is a mistake, not a plan.
    static let farthest: TimeInterval = 10 * 366 * 86_400

    /// Main thread.
    private var running = false
    private var generation = 0
    private var failures = 0
    /// Phone alarms set here by voice → the assistant's number for them (so a cancel can cross them out).
    private static let phoneNotesKey = "assistantPhoneNotes"
    /// Tests point it somewhere else.
    var testAssistant: Assistant?

    private var assistant: Assistant? {
        if let testAssistant { return testAssistant }
        let p = Prefs.shared
        return p.assistantAlarms ? p.assistant : nil
    }

    /// Starts or stops with the setting. Main thread.
    func update() {
        DispatchQueue.main.async { [self] in
            let on = assistant != nil
            guard on != running else { return }
            running = on
            generation += 1
            failures = 0
            Log.write("assistant alarms: \(on ? "on" : "off")")
            if on { poll(generation) }
        }
    }

    func start() {
        // After sleep the waiting request is dead: start a fresh one at once.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.generation += 1
            self.failures = 0
            self.poll(self.generation)
        }
        update()
    }

    // MARK: Asking for alarms

    private func poll(_ gen: Int) {
        guard running, gen == generation, let assistant else { return }
        assistant.call("GET", "acts?device=\(Self.device)&wait=\(Self.wait)", timeout: TimeInterval(Self.wait + 20)) { [weak self] code, json in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if code == 200, let json {
                    self.failures = 0
                    let acts = json["acts"] as? [[String: Any]] ?? []
                    let skew = (json["server_now"] as? String).flatMap(Self.date).map { abs($0.timeIntervalSinceNow) } ?? 0
                    // Ask again only once these are claimed, or the same open ones would come straight back.
                    let group = DispatchGroup()
                    for act in acts { group.enter(); self.handle(act, assistant: assistant, clockOff: skew > 120) { group.leave() } }
                    group.notify(queue: .main) { self.poll(gen) }
                } else {
                    // Off, asleep or out of reach: try again later, more slowly each time (30 s … 5 min).
                    self.failures += 1
                    if self.failures == 1 || code == 401 || code == 403 { Log.write("assistant alarms: no answer (http=\(code)), trying again") }
                    let pause = min(300, 30 * pow(2, Double(min(self.failures - 1, 4))))
                    DispatchQueue.main.asyncAfter(deadline: .now() + pause) { self.poll(gen) }
                }
            }
        }
    }

    /// What one act asks for, checked. nil = fine.
    enum Order { case ring(Date, String), cancel(Alarm?) }

    static func order(_ act: [String: Any], now: Date = Date(), alarms: [Alarm]) -> Result<Order, Refusal> {
        let kind = act["kind"] as? String ?? ""
        switch kind {
        case "alarm", "timer":
            guard let text = act["at"] as? String, let at = date(text) else { return .failure(.init("no time with a time zone")) }
            guard at.timeIntervalSince(now) > 0 else { return .failure(.init("time already passed")) }
            guard at.timeIntervalSince(now) <= farthest else { return .failure(.init("more than 10 years away")) }
            let label = (act["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.count <= 80 else { return .failure(.init("label too long")) }
            guard !label.contains(where: { $0.isNewline }), label.range(of: #"(https?://|www\.|\w\.(com|org|net|cat|io)\b)"#, options: [.regularExpression, .caseInsensitive]) == nil
            else { return .failure(.init("label isn't plain text")) }
            return .success(.ring(at, label))
        case "cancel":
            if let ref = (act["ref"] as? NSNumber)?.intValue { return .success(.cancel(alarms.first { $0.act == ref })) }
            if let note = (act["ref_note"] as? NSNumber)?.intValue { return .success(.cancel(alarms.first { $0.note == note })) }
            return .failure(.init("cancel without ref"))
        default:
            return .failure(.init("unknown kind \(kind)"))
        }
    }
    struct Refusal: Error { let why: String; init(_ why: String) { self.why = why } }

    private func handle(_ act: [String: Any], assistant: Assistant, clockOff: Bool, finished: @escaping () -> Void) {
        guard let id = (act["id"] as? NSNumber)?.intValue, (act["device"] as? String ?? Self.device) == Self.device else { return finished() }
        assistant.call("POST", "acts/claim", ["id": id, "device": Self.device]) { code, _ in
            guard code == 200 else { return DispatchQueue.main.async(execute: finished) }  // another copy (or a later request) has it
            DispatchQueue.main.async {
                defer { finished() }
                var result = "set", note = ""
                if clockOff {
                    result = "failed"; note = "clock: this Mac's time is more than 2 minutes off"
                } else {
                    switch Self.order(act, alarms: Alarms.shared.all) {
                    case .failure(let refusal):
                        result = "failed"; note = refusal.why
                    case .success(.ring(let at, let label)):
                        Alarms.shared.add(at: at, label: label, act: id)
                        if SpeakerMute.outputIsSilent { note = "the Mac's sound is off now" }
                    case .success(.cancel(let alarm)):
                        if let alarm { Alarms.shared.remove([alarm], told: false) } else { result = "failed"; note = "no such alarm on this Mac" }
                    }
                }
                Log.write("assistant alarms: act \(act["kind"] ?? "") \(result)\(note.isEmpty ? "" : " (\(note))")")
                var body: [String: Any] = ["id": id, "device": Self.device, "result": result]
                if !note.isEmpty { body["note"] = note }
                assistant.call("POST", "acts/done", body) { _, _ in }
            }
        }
    }

    // MARK: Telling it about alarms set here

    /// An alarm set on this Mac by voice. Main thread.
    func noted(_ alarm: Alarm) {
        guard alarm.act == nil, alarm.note == nil, let assistant else { return }
        assistant.call("POST", "acts/note", ["kind": "alarm", "at": Self.text(alarm.at), "label": String(alarm.label.prefix(80)), "device": Self.device]) { code, json in
            guard code == 200, let note = (json?["id"] as? NSNumber)?.intValue else { return }
            DispatchQueue.main.async { Alarms.shared.setNote(note, for: alarm.id) }
        }
    }

    /// An alarm set on the phone through this Mac.
    func notedOnPhone(phoneID: String, at: Date, label: String) {
        guard let assistant else { return }
        assistant.call("POST", "acts/note", ["kind": "alarm", "at": Self.text(at), "label": String(label.prefix(80)), "device": "phone"]) { code, json in
            guard code == 200, let note = (json?["id"] as? NSNumber)?.intValue else { return }
            DispatchQueue.main.async {
                var map = UserDefaults.standard.dictionary(forKey: Self.phoneNotesKey) as? [String: Int] ?? [:]
                map[phoneID] = note
                UserDefaults.standard.set(map, forKey: Self.phoneNotesKey)
            }
        }
    }

    /// You cancelled it here (or on the phone through here): cross it out at the assistant too.
    func cancelled(_ alarm: Alarm) { if let note = alarm.note { crossOut(note) } }
    func cancelledOnPhone(phoneID: String) {
        var map = UserDefaults.standard.dictionary(forKey: Self.phoneNotesKey) as? [String: Int] ?? [:]
        guard let note = map.removeValue(forKey: phoneID) else { return }
        UserDefaults.standard.set(map, forKey: Self.phoneNotesKey)
        crossOut(note)
    }
    private func crossOut(_ note: Int) {
        assistant?.call("POST", "acts/note", ["id": note, "cancelled": true]) { _, _ in }
    }

    // MARK: Times

    /// ISO 8601 with a time zone (`2026-12-15T09:00:00+01:00`, `…Z`, with or without seconds/fractions). A time without one is refused.
    static func date(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = full.date(from: text) ?? plain.date(from: text) { return d }
        // Without seconds: 2026-12-15T09:00+01:00
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return f.date(from: text)
    }

    static func text(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: date)
    }
}
