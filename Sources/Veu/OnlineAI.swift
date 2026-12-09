import Foundation

/// The one optional thing in Veu that uses the internet: Ask Veu can be answered by GLM on your
/// own Hetzner account instead of a model on this Mac. Off unless you choose it in Settings › AI
/// and store your own key. It sends the question as text, any text you had selected and
/// the earlier messages of that conversation, and (if you allow it, only when the question needs it) one
/// picture of the screen: never audio, dictations or lectures. If you connect your own assistant (AskTools),
/// what that one answers goes along too.
enum OnlineAI {
    static let model = "zai-org/GLM-5.3-Flash"
    private static let url = URL(string: "https://inference.hetzner.com/v1/chat/completions")!

    /// Keychain items that may hold the key. `garbi-glm` is shared with Eloi's study app.
    private static let keyServices = ["veu-glm", "garbi-glm"]
    static let keyCommand = "security add-generic-password -U -a \"$USER\" -s veu-glm -w"

    /// The key, read through macOS's `security` tool so a new build of Veu doesn't bring up a
    /// Keychain prompt. Never logged or kept. Takes a moment: call off the main thread.
    private static func key() -> String? {
        for service in keyServices { if let key = keychain(service) { return key } }
        return nil
    }

    static func keychain(_ service: String) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", service, "-w"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let key = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 && !key.isEmpty ? key : nil
    }

    /// `done` is called on the main thread.
    static func hasKey(_ done: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = key() != nil
            DispatchQueue.main.async { done(found) }
        }
    }

    /// How many times the model may look things up before it has to answer.
    private static let toolRounds = 4

    /// nil = no key, no internet, or an error: the caller answers with a model on this Mac instead.
    /// `done` also gets the names of the tools the model used, and is called on the main thread.
    static func chat(messages: [[String: String]], picture: Data? = nil, tools: [AskTool] = [],
                     done: @escaping (String?, Set<String>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let key = key() else {
                Log.write("ai ask online: no key")
                return DispatchQueue.main.async { done(nil, []) }
            }
            var sent: [[String: Any]] = messages
            if let picture, let last = messages.last?["content"] {  // the picture goes with the question
                sent[sent.count - 1]["content"] = [
                    ["type": "text", "text": last + "\n(Here is a picture of the user's screen right now. Answer the request.)"],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + picture.base64EncodedString()]],
                ] as [[String: Any]]
            }
            var used: Set<String> = []
            var several = false  // looked up more than one thing: the model has to put them together
            func ask(_ round: Int) {
                send(sent, key: key, tools: round < toolRounds ? tools : [], pictureKB: picture.map { $0.count / 1024 }) { message in
                    guard let message else { return DispatchQueue.main.async { done(nil, used) } }
                    let calls = round < toolRounds ? message["tool_calls"] as? [[String: Any]] ?? [] : []
                    guard !calls.isEmpty else {
                        let text = Ollama.tidyReply(message["content"] as? String ?? "")
                        return DispatchQueue.main.async { done(text.isEmpty ? nil : text, used) }
                    }
                    sent.append(["role": "assistant", "content": message["content"] as? String ?? "", "tool_calls": calls])
                    if calls.count > 1 || round > 0 { several = true }
                    run(calls[...]) { ask(round + 1) }
                }
            }
            func run(_ calls: ArraySlice<[String: Any]>, then next: @escaping () -> Void) {
                guard let call = calls.first else { return next() }
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                let args = (function["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
                let finish = { (result: AskTool.Result) in
                    switch result {
                    case .answer(let text) where !several:
                        DispatchQueue.main.async { done(Ollama.tidyReply(text.replacingOccurrences(of: "**", with: "")), used) }
                    case .answer(let text), .forModel(let text):
                        sent.append(["role": "tool", "tool_call_id": call["id"] as? String ?? "", "content": text])
                        run(calls.dropFirst(), then: next)
                    }
                }
                guard let tool = tools.first(where: { $0.name == name }) else { return finish(.forModel("There is no such tool.")) }
                used.insert(name)
                tool.run(args ?? [:], finish)
            }
            ask(0)
        }
    }

    /// One request. `done` gets the model's message, or nil; off the main thread.
    private static func send(_ messages: [[String: Any]], key: String, tools: [AskTool], pictureKB: Int?,
                             done: @escaping ([String: Any]?) -> Void) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        var body: [String: Any] = ["model": model, "reasoning_effort": "low", "temperature": 0.2, "messages": messages]
        if !tools.isEmpty { body["tools"] = tools.map(\.definition) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let start = Date()
        let session = URLSession(configuration: .ephemeral)  // no cache or cookies on disk
        session.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let message = code == 200 ? (json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] : nil
            Log.write("ai ask online\(pictureKB.map { " with a picture of \($0) KB" } ?? "") in \(Int(Date().timeIntervalSince(start) * 1000)) ms, http=\(code), ok=\(message != nil)")
            done(message)
        }.resume()
        session.finishTasksAndInvalidate()
    }
}

/// Ask Veu: online if you chose that, otherwise (or if it fails) a model on this Mac.
enum AskVeu {
    /// Opens a past conversation in the notch, to go on with it (set by the app).
    static var onContinue: (Conversation) -> Void = { _ in }

    /// Where an answer came from.
    struct Source {
        var online = false, sawScreen = false
        /// The name of your own assistant, if it was asked.
        var assistant: String?
        /// What your assistant waits for your yes to (shown with buttons under the answer).
        var approvals: [Approval] = []
        static let mac = Source()
    }

    static func source(_ turn: AskTurn) -> String {
        guard turn.online else { return L("Answered on this Mac") }
        let text = turn.sawScreen == true ? L("GLM · sent to Hetzner with your screen") : L("GLM · sent to Hetzner")
        return turn.assistant.map { text.replacingOccurrences(of: "GLM", with: "GLM + \($0)") } ?? text
    }

    /// Loads the local model while you speak, if it's the one that will answer.
    static func warm(online: Bool, model: String) {
        guard !model.isEmpty else { return }
        guard online else { return Ollama.warm(model) }
        OnlineAI.hasKey { if !$0 { Ollama.warm(model) } }
    }

    /// `model` is the one on this Mac; with `online` it's only used if GLM can't answer.
    /// `small` answers if `model` fails at once (it isn't installed).
    /// `canSee`: GLM may ask for a picture of the screen. `assistant`: your own one, if GLM may ask it. `acts`: GLM may set alarms and open apps. `done` on the main thread; nil if nothing could answer.
    static func answer(_ question: String, selection: String?, earlier: [AskTurn] = [], online: Bool, canSee: Bool = false, assistant: Assistant? = nil,
                       acts: Bool = false, model: String, small: String, done: @escaping (String?, Source) -> Void) {
        func local() {
            guard !model.isEmpty else { return done(nil, .mac) }
            let messages = Ollama.askMessages(question, selection: selection, earlier: earlier)
            let start = Date()
            Ollama.ask(messages, model: model) { reply in
                guard reply == nil, !small.isEmpty, small != model, Date().timeIntervalSince(start) < 5 else {
                    return done(reply, .mac)
                }
                Log.write("ai ask: \(model) not available, using \(small)")
                Ollama.ask(messages, model: small) { done($0, .mac) }
            }
        }
        guard online else { return local() }
        let box = ApprovalBox()
        let tools = [assistant?.tool(said: question, alone: selection == nil && earlier.allSatisfy { $0.assistant != nil }, approvals: box)].compactMap { $0 } + (acts ? MacTools.all : [])
        let messages = Ollama.askMessages(question, selection: selection, earlier: earlier, canSee: canSee, assistant: assistant?.name, acts: acts)
        OnlineAI.chat(messages: messages, tools: tools) { reply, used in
            guard let reply else { return local() }
            let helper = used.contains(Assistant.toolName) ? assistant?.name : nil
            let source = Source(online: true, assistant: helper, approvals: box.all)
            guard canSee, reply.uppercased().contains(Ollama.screenMark) else { return done(reply, source) }
            Task {
                let picture = await ScreenLook.picture()
                await MainActor.run {
                    guard let picture else {
                        ScreenLook.requestAccess()
                        return done(L("To look at your screen, allow Veu in System Settings › Privacy & Security › Screen & System Audio Recording, then open Veu again."), source)
                    }
                    OnlineAI.chat(messages: messages, picture: picture, tools: tools) { seen, usedNow in
                        let source = Source(online: true, sawScreen: true,
                                            assistant: usedNow.contains(Assistant.toolName) ? assistant?.name : helper, approvals: box.all)
                        // (It can't ask twice.)
                        let text = seen?.replacingOccurrences(of: Ollama.screenMark, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                        done(text?.isEmpty == false ? text : nil, source)
                    }
                }
            }
        }
    }
}
