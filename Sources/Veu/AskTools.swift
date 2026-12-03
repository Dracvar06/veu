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
    func tool(said: String, alone: Bool) -> AskTool {
        AskTool(
            name: Self.toolName,
            description: "Ask \(name), the user's personal assistant. It may see their calendar, email, plans, menus and the "
                + "weather, save reminders and notes about what they did, and change or undo changes in their plan. It says so if it can't do something.",
            properties: ["question": ["type": "string",
                                      "description": "The request in the user's own words, with every number and name exactly as they said it (5.12 may be a problem, not a date). Only add what's missing from earlier in this conversation"],
                         "show_as_is": ["type": "boolean",
                                        "description": "true (usual) if \(name)'s answer is all the user needs; it's faster. false if you must do something with it: write a message, compare, calculate, translate"]],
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
                    // A line with ✏️ is the assistant's list of what it changed: you always see that whole.
                    return done(args["show_as_is"] as? Bool == true || reply.contains("✏️") ? .answer(reply) : .forModel("\(name) answered:\n\(reply)"))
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
}
