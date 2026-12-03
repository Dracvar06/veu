import Foundation

/// The one optional thing in Veu that uses the internet: Ask Veu can be answered by GLM on your
/// own Hetzner account instead of a model on this Mac. Off unless you choose it in Settings › AI
/// and store your own key. It sends the question as text, any text you had selected and
/// the earlier messages of that conversation: never audio, dictations, lectures or command mode.
enum OnlineAI {
    static let model = "zai-org/GLM-5.3-Flash"
    private static let url = URL(string: "https://inference.hetzner.com/v1/chat/completions")!

    /// Keychain items that may hold the key. `garbi-glm` is shared with Eloi's study app.
    private static let keyServices = ["veu-glm", "garbi-glm"]
    static let keyCommand = "security add-generic-password -U -a \"$USER\" -s veu-glm -w"

    /// The key, read through macOS's `security` tool so a new build of Veu doesn't bring up a
    /// Keychain prompt. Never logged or kept. Takes a moment: call off the main thread.
    private static func key() -> String? {
        for service in keyServices {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p.arguments = ["find-generic-password", "-s", service, "-w"]
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let key = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus == 0, !key.isEmpty { return key }
        }
        return nil
    }

    /// `done` is called on the main thread.
    static func hasKey(_ done: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = key() != nil
            DispatchQueue.main.async { done(found) }
        }
    }

    /// nil = no key, no internet, or an error: the caller answers with a model on this Mac instead.
    static func chat(messages: [[String: String]], done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let key = key() else {
                Log.write("ai ask online: no key")
                return DispatchQueue.main.async { done(nil) }
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": model, "reasoning_effort": "low", "temperature": 0.2, "messages": messages,
            ] as [String: Any])
            let start = Date()
            let session = URLSession(configuration: .ephemeral)  // no cache or cookies on disk
            session.dataTask(with: req) { data, response, _ in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                var reply: String?
                if code == 200, let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
                   let content = message["content"] as? String {
                    let text = Ollama.tidyReply(content)
                    if !text.isEmpty { reply = text }
                }
                Log.write("ai ask online in \(Int(Date().timeIntervalSince(start) * 1000)) ms, http=\(code), ok=\(reply != nil)")
                DispatchQueue.main.async { done(reply) }
            }.resume()
            session.finishTasksAndInvalidate()
        }
    }
}

/// Ask Veu: online if you chose that, otherwise (or if it fails) a model on this Mac.
enum AskVeu {
    /// Opens a past conversation in the notch, to go on with it (set by the app).
    static var onContinue: (Conversation) -> Void = { _ in }

    static func source(online: Bool) -> String { online ? L("GLM · sent to Hetzner") : L("Answered on this Mac") }

    /// Loads the local model while you speak, if it's the one that will answer.
    static func warm(online: Bool, model: String) {
        guard !model.isEmpty else { return }
        guard online else { return Ollama.warm(model) }
        OnlineAI.hasKey { if !$0 { Ollama.warm(model) } }
    }

    /// `model` is the one on this Mac; with `online` it's only used if GLM can't answer.
    /// `small` answers if `model` fails at once (it isn't installed).
    /// `done(answer, online)` on the main thread; nil if nothing could answer.
    static func answer(_ question: String, selection: String?, earlier: [AskTurn] = [], online: Bool, model: String,
                       small: String, done: @escaping (String?, _ online: Bool) -> Void) {
        let messages = Ollama.askMessages(question, selection: selection, earlier: earlier)
        func local() {
            guard !model.isEmpty else { return done(nil, false) }
            let start = Date()
            Ollama.ask(messages, model: model) { reply in
                guard reply == nil, !small.isEmpty, small != model, Date().timeIntervalSince(start) < 5 else {
                    return done(reply, false)
                }
                Log.write("ai ask: \(model) not available, using \(small)")
                Ollama.ask(messages, model: small) { done($0, false) }
            }
        }
        guard online else { return local() }
        OnlineAI.chat(messages: messages) { reply in
            if let reply { done(reply, true) } else { local() }
        }
    }
}
