import Foundation

/// Veu's folders and files. (The user's choices live in `Prefs`.)
enum Settings {
    static var supportDir: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Veu", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let modelFileName = "ggml-large-v3-turbo.bin"
    static let modelDownloadURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!
    static let modelSizeBytes: Int64 = 1_624_555_275

    static var modelURL: URL { supportDir.appendingPathComponent("models/\(modelFileName)") }

    /// Other dictation apps that keep the same model; Veu clones it instead of downloading.
    static var existingModelCopies: [URL] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ["vowen/models", "com.prakashjoshipax.VoiceInk/WhisperModels", "MacWhisper/models"].map {
            support.appendingPathComponent($0).appendingPathComponent(modelFileName)
        }
    }

    /// Words from the first version's words.txt (now kept in words.json).
    static var legacyWords: [String] {
        let url = supportDir.appendingPathComponent("words.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Veu.log")
    }
}

/// Small local log with timings only (never the dictated text).
enum Log {
    private static let queue = DispatchQueue(label: "veu.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        queue.async {
            let url = Settings.logURL
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8)!)
                try? handle.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        if CommandLine.arguments.contains("--verbose") { FileHandle.standardError.write(line.data(using: .utf8)!) }
    }
}
