import Foundation

/// Something the online model may ask Veu to look up before it answers.
struct AskTool {
    let name: String
    let description: String
    let properties: [String: [String: String]]
    let required: [String]
    /// Runs off the main thread and always gives something back (a failure is text for the model too).
    let run: ([String: Any], _ done: @escaping (Result) -> Void) -> Void

    enum Result {
        case forModel(String)
        /// Already the answer: it's shown as it is, without asking the model again.
        case answer(String)
    }

    var definition: [String: Any] {
        ["type": "function", "function": [
            "name": name, "description": description,
            "parameters": ["type": "object", "properties": properties, "required": required] as [String: Any],
        ] as [String: Any]]
    }
}

/// Something your assistant wants to do but asks you first (a change to your plan, a draft…). You answer in the card.
struct Approval: Codable, Equatable, Identifiable {
    var id: Int
    /// One line: what it would do.
    var what: String
    /// The exact draft or change.
    var detail: String
    /// Why it's asking instead of just doing it.
    var why: String
    /// The assistant's reply once you said yes or no.
    var outcome: String?
    /// True while your yes or no is on its way.
    var sending: Bool?
    /// How to undo it, if it says.
    var after: String?
    /// "Yes, and don't ask again for this kind" is allowed, with this label.
    var canAlways: Bool?
    var alwaysLabel: String?

    /// Your answer. `edit`: change it first (the assistant asks what to change); `always`: yes, and don't ask again for this kind.
    enum Answer: String { case yes, no, edit, always }

    static func list(_ json: Any?) -> [Approval] {
        (json as? [[String: Any]] ?? []).compactMap { a in
            guard let id = (a["id"] as? NSNumber)?.intValue, let what = a["what"] as? String else { return nil }
            let after = (a["after"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Approval(id: id, what: what, detail: a["detail"] as? String ?? "", why: a["why"] as? String ?? "",
                            after: after?.isEmpty == false ? after : nil, canAlways: a["can_always"] as? Bool == true ? true : nil,
                            alwaysLabel: (a["always_label"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }
}

/// Collects the approvals an answer created (written from the network thread, read on main).
final class ApprovalBox {
    private let lock = NSLock()
    private var items: [Approval] = []
    func add(_ new: [Approval]) { lock.lock(); items += new.filter { n in !items.contains { $0.id == n.id } }; lock.unlock() }
    var all: [Approval] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Your own assistant, on a machine of yours, which knows things Veu doesn't (your calendar, your plans). Optional, and
/// off unless you turn it on and give its address. Veu only passes it a question: `POST <address>` with
/// `{"text", "said"}` and the key from the Keychain as a Bearer token, answered with `{"reply"}`.
struct Assistant {
    static let toolName = "ask_assistant"
    private static let keyService = "veu-assistant"
    static let keyCommand = "security add-generic-password -U -a \"$USER\" -s veu-assistant -w"
    /// Test runs say so, and the assistant can leave them out of its memory.
    static var isTest = false

    let name: String
    private let url: URL

    /// nil if the address can't be one.
    init?(name: String, address: String) {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(url.scheme), url.host?.isEmpty == false else { return nil }
        self.url = url
        let name = name.trimmingCharacters(in: .whitespaces)
        self.name = name.isEmpty ? L("Assistant") : name
    }

    /// `done` is called on the main thread.
    static func hasKey(_ done: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = OnlineAI.keychain(keyService) != nil
            DispatchQueue.main.async { done(found) }
        }
    }

    /// `said`: your own words, for when the assistant writes something down. `alone`: they make sense without anything else
    /// (no selected text, and any earlier messages were the assistant's, which remembers them).
    /// The last turns of this conversation, oldest first, as `earlier` [{"user", "veu"}]: what the user's words refer to. Hermes's checker
    /// only saw "ask Hermes to write the Gmail draft" and guessed which draft from its own memory (Dec 8).
    static func earlierTurns(_ earlier: [AskTurn], limit: Int = 4000) -> [[String: String]] {
        var out: [[String: String]] = [], room = limit
        for t in earlier.suffix(6).reversed() {
            let user = String(t.question.prefix(800)), veu = String(t.answer.prefix(800))
            room -= user.count + veu.count
            guard room >= 0 else { break }
            out.insert(["user": user, "veu": veu], at: 0)
        }
        return out
    }

    func tool(said: String, alone: Bool, earlier: [AskTurn] = [], approvals: ApprovalBox? = nil) -> AskTool {
        AskTool(
            name: Self.toolName,
            description: "Ask \(name), the user's personal assistant. It may see their calendar, email, plans, menus and the "
                + "weather, save email drafts, reminders and notes about what they did, change or undo changes in their plan, and may search the web. It says so if it can't do something.",
            properties: ["question": ["type": "string",
                                      "description": "What the user's LATEST message asks for, in their own words, with every number and name exactly as they said it (5.12 may be a problem, not a date). Only add what's missing from earlier in this conversation. Never a request they didn't make"],
                         "show_as_is": ["type": "boolean",
                                        "description": "true (almost always): the user sees \(name)'s answer as it is. false only if the user asked you to do something more with it: write a message from it, translate it, compare or calculate. Rewording, shortening or a different language of the answer are not reasons"]],
            required: ["question", "show_as_is"]
        ) { args, done in
            // Your words as they are, when nothing has to be added or left out: the model once turned "5.12" into a date.
            let exact = alone && args["show_as_is"] as? Bool == true
            guard let question = exact ? said : args["question"] as? String, !question.isEmpty else { return done(.forModel("No question given.")) }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 90  // changing a plan can take half a minute
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key = OnlineAI.keychain(Self.keyService) { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            var body: [String: Any] = ["text": question, "said": said]
            if !earlier.isEmpty { body["earlier"] = Self.earlierTurns(earlier) }
            if Self.isTest { body["test"] = true }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            let start = Date()
            let limits = URLSessionConfiguration.ephemeral
            limits.timeoutIntervalForResource = 90
            let session = URLSession(configuration: limits)
            session.dataTask(with: req) { data, response, error in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                Log.write("ai ask assistant in \(Int(Date().timeIntervalSince(start) * 1000)) ms, http=\(code)\(error.map { ", error \(($0 as NSError).code)" } ?? "")")
                if code == 200, let reply = json?["reply"] as? String {
                    let waiting = Approval.list(json?["approvals"])
                    approvals?.add(waiting)
                    // A line with ✏️ is the assistant's list of what it changed: you always see that whole. So is a reply that
                    // waits for your yes (the card shows the buttons under it).
                    if args["show_as_is"] as? Bool == true || reply.contains("✏️") || !waiting.isEmpty { return done(.answer(reply)) }
                    return done(.forModel("\(name) answered:\n\(reply)"))
                }
                let guess = "Tell the user so, and don't guess the answer."
                if (error as? URLError)?.code == .timedOut {
                    done(.forModel("\(name) didn't answer in time. If the request was to save something, it may or may not be saved. \(guess)"))
                } else if code == 401 || code == 403 {
                    done(.forModel("\(name) refused Veu's key. It has to be stored again (Veu's Settings › AI). \(guess)"))
                } else {
                    done(.forModel("\(name) can't be reached right now: its machine, or the connection to it, may be off. \(guess)"))
                }
            }.resume()
            session.finishTasksAndInvalidate()
        }
    }

    /// Another route of the same assistant, next to the address (`.../ask` → `.../acts`), with the key. `done` on a background
    /// thread with the status (0 = no answer) and the JSON.
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval = 20,
              done: @escaping (Int, [String: Any]?) -> Void) {
        var parts = URLComponents(url: url.deletingLastPathComponent().appendingPathComponent(path.components(separatedBy: "?")[0]),
                                  resolvingAgainstBaseURL: false)
        if path.contains("?") { parts?.percentEncodedQuery = path.components(separatedBy: "?")[1] }
        guard let target = parts?.url else { return done(0, nil) }
        var req = URLRequest(url: target)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        DispatchQueue.global(qos: .utility).async {
            if let key = OnlineAI.keychain(Self.keyService) { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 5
            let session = URLSession(configuration: config)
            session.dataTask(with: req) { data, response, _ in
                done((response as? HTTPURLResponse)?.statusCode ?? 0, data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])
            }.resume()
            session.finishTasksAndInvalidate()
        }
    }

    /// Your answer to something the assistant asked about: `POST <same place>/approve` with `{"id", "answer"}` (and `"yes"`
    /// for yes and no, which older assistants read), answered with `{"reply"}`. `done` on the main thread, with the reply to
    /// show, or nil if it couldn't be sent.
    func approve(_ id: Int, answer: Approval.Answer, done: @escaping (String?) -> Void) {
        var req = URLRequest(url: url.deletingLastPathComponent().appendingPathComponent("approve"))
        req.httpMethod = "POST"
        req.timeoutInterval = 60  // a yes runs the change, which can take a while
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["id": id, "answer": answer.rawValue]
        if answer == .yes || answer == .no { body["yes"] = answer == .yes }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        DispatchQueue.global(qos: .userInitiated).async {
            if let key = OnlineAI.keychain(Self.keyService) { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            let session = URLSession(configuration: .ephemeral)
            let start = Date()
            session.dataTask(with: req) { data, response, error in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                Log.write("ai assistant approve in \(Int(Date().timeIntervalSince(start) * 1000)) ms, http=\(code)\(error.map { ", error \(($0 as NSError).code)" } ?? "")")
                let reply = code == 200 ? (json?["reply"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } : nil
                DispatchQueue.main.async { done(reply?.isEmpty == false ? reply : nil) }
            }.resume()
            session.finishTasksAndInvalidate()
        }
    }
}
