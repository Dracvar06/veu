import Foundation

/// A model server on this Mac that speaks the OpenAI API (llama.cpp's `llama-server`, LM Studio…), used by Ask Veu
/// only when GLM online couldn't answer. Optional and off: set with
/// `defaults write local.veu.app askServer http://127.0.0.1:PORT` and `askServerModel NAME`.
/// Plain answers only: no tools, no assistant, no screen.
struct LocalServer {
    let address: URL
    let model: String

    init?(address: String, model: String) {
        guard !address.isEmpty, !model.isEmpty, let url = URL(string: address), let host = url.host,
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }  // this Mac only
        self.address = url
        self.model = model
    }

    /// How it's called in the card: "qwen4" → "Qwen4".
    var name: String { model.prefix(1).uppercased() + model.dropFirst() }

    /// Whether the model is in memory already (`GET /health` → `loaded`). nil if it doesn't say; `done` on the main thread.
    func isLoaded(_ done: @escaping (Bool?) -> Void) {
        var req = URLRequest(url: address.appendingPathComponent("health"))
        req.timeoutInterval = 2
        URLSession(configuration: .ephemeral).dataTask(with: req) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            DispatchQueue.main.async { done(json?["loaded"] as? Bool) }
        }.resume()
    }

    /// One plain answer. nil if the server is off or fails; `done` on the main thread.
    /// A cold start loads the model first (Qwen4: ~30 s), so the wait is long.
    func ask(_ messages: [[String: String]], done: @escaping (String?) -> Void) {
        var req = URLRequest(url: address.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "stream": false, "temperature": 0.3, "messages": messages,
                                   "chat_template_kwargs": ["enable_thinking": false]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let start = Date()
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let content = ((json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
            let text = content.map(Ollama.tidyReply) ?? ""
            Log.write("ai ask on this Mac's server (\(model)) in \(Int(Date().timeIntervalSince(start) * 1000)) ms, http=\(code), ok=\(!text.isEmpty)")
            DispatchQueue.main.async { done(text.isEmpty ? nil : text) }
        }.resume()
        session.finishTasksAndInvalidate()
    }
}
