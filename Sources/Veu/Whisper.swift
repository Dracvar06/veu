import CWhisper
import Foundation

/// Keeps one whisper.cpp model loaded and runs transcriptions one at a time.
final class Whisper {
    private var context: OpaquePointer?
    private let queue = DispatchQueue(label: "veu.whisper", qos: .userInitiated)

    /// Loaded, or loading right now. Work queued after a load waits for it,
    /// so a dictation can start while the model is still coming in.
    private(set) var isLoadedOrLoading = false

    /// Loads the model in the background. Calls `done` on the main thread.
    func load(path: String, done: @escaping (Bool) -> Void) {
        isLoadedOrLoading = true
        queue.async {
            let start = Date()
            // Silence whisper.cpp's chatty logging.
            whisper_log_set({ _, _, _ in }, nil)
            ggml_log_set({ _, _, _ in }, nil)
            // ggml keeps Metal (graphics chip) and CPU code in add-on files: inside the app
            // when it's bundled, otherwise in Homebrew's folder.
            Whisper.loadBackendsOnce()
            var params = whisper_context_default_params()
            params.use_gpu = true
            params.flash_attn = true
            self.context = whisper_init_from_file_with_params(path, params)
            let ok = self.context != nil
            if ok { self.warmUp() }
            Log.write("model load ok=\(ok) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            DispatchQueue.main.async {
                if !ok { self.isLoadedOrLoading = false }
                done(ok)
            }
        }
    }

    /// Frees the model's memory (about 1.6 GB). With `wait`, returns only once it's done;
    /// that's needed before the app exits, or Metal aborts on exit.
    func unload(wait: Bool = false) {
        isLoadedOrLoading = false
        let work = {
            if let context = self.context {
                whisper_free(context)
                Log.write("model unloaded to free memory")
            }
            self.context = nil
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Runs one second of silence through the model so the first real dictation is fast.
    private func warmUp() {
        let silence = [Float](repeating: 0, count: 16_000)
        _ = run(samples: silence, language: "en", prompt: nil)
    }

    private static var backendsLoaded = false
    private static func loadBackendsOnce() {
        guard !backendsLoaded else { return }
        backendsLoaded = true
        if let frameworks = Bundle.main.privateFrameworksPath,
           FileManager.default.fileExists(atPath: frameworks + "/libggml-metal.so") {
            ggml_backend_load_all_from_path(frameworks)
        } else {
            ggml_backend_load_all()
        }
    }

    /// Transcribes 16 kHz mono samples. `language` is a code or "auto"; with "auto",
    /// Whisper picks the most likely of `candidates`. Calls `done` on the main thread.
    func transcribe(samples: [Float], language: String, candidates: [String] = ["en"], prompt: String?,
                    done: @escaping (_ text: String, _ language: String) -> Void) {
        stopPreview()
        queue.async {
            self.setAbort(false)
            let start = Date()
            let result = self.run(samples: samples, language: language, candidates: candidates, prompt: prompt)
            let words = self.lastRunWords
            Log.write("transcribed \(samples.count / 16) ms of audio in \(Int(Date().timeIntervalSince(start) * 1000)) ms, lang=\(result.1), chars=\(result.0.count)")
            DispatchQueue.main.async {
                self.lastWords = words
                done(result.0, result.1)
            }
        }
    }

    // MARK: Live preview

    /// True while a preview is queued or running (main thread only), so they never pile up.
    private(set) var previewBusy = false
    private let abortLock = NSLock()
    private var abortFlag = false
    private func setAbort(_ value: Bool) { abortLock.lock(); abortFlag = value; abortLock.unlock() }
    fileprivate func shouldAbort() -> Bool { abortLock.lock(); defer { abortLock.unlock() }; return abortFlag }

    /// Makes a running preview give up, so the real transcription starts at once.
    func stopPreview() { setAbort(true) }

    /// A quick, rough transcription of the audio so far, shown while you speak; skipped if one
    /// is already running, and stopped as soon as the real transcription is asked for.
    /// Calls `done` on the main thread (not at all if it was stopped).
    func preview(samples: [Float], language: String, candidates: [String], prompt: String?,
                 done: @escaping (_ text: String, _ language: String) -> Void) {
        guard !previewBusy else { return }
        previewBusy = true
        setAbort(false)
        queue.async {
            let start = Date()
            var result: (String, String)?
            if !self.shouldAbort() {
                let (segments, used) = self.runSegments(samples: samples, language: language, candidates: candidates,
                                                        prompt: prompt, timestamps: false, preview: true)
                if !self.shouldAbort() { result = (segments.map(\.text).joined(), used) }
            }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            DispatchQueue.main.async {
                self.previewBusy = false
                if let result {
                    Log.write("preview \(samples.count / 16) ms of audio in \(ms) ms")
                    done(result.0, result.1)
                }
            }
        }
    }

    private var threads: Int32 { Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))) }

    /// Must run on `queue`. Returns the most likely of `candidates`. Whisper on its own
    /// often hears Catalan as Spanish or Portuguese, so we only let it pick from the
    /// languages you speak.
    private func detectLanguage(_ samples: [Float], candidates: [String]) -> String {
        guard let context else { return "en" }
        if candidates.count == 1 { return candidates[0] }
        let ok = samples.withUnsafeBufferPointer { buffer in
            whisper_pcm_to_mel(context, buffer.baseAddress, Int32(buffer.count), threads)
        }
        guard ok == 0 else { return "en" }
        var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        guard whisper_lang_auto_detect(context, 0, threads, &probs) >= 0 else { return "en" }
        let valid = candidates.filter { whisper_lang_id($0) >= 0 }
        // Languages you boost count more (Settings › Languages), so they win when Whisper hesitates
        // (Catalan 0.27 against Spanish 0.67), but not when it's sure of another one. In Eloi's 131
        // logged detections, Catalan 3× fixed the Catalan/Spanish mix-ups and turned nothing else
        // into Catalan; 5× did once.
        let boosts = (UserDefaults.standard.dictionary(forKey: "languageBoosts") as? [String: Double]) ?? [:]
        func boost(_ code: String) -> Float { Float(boosts[code] ?? 1) }
        func score(_ code: String) -> Float { probs[Int(whisper_lang_id(code))] * boost(code) }
        let best = valid.max { score($0) < score($1) } ?? "en"
        let summary = valid.map { "\($0)=\(String(format: "%.2f", probs[Int(whisper_lang_id($0))]))" }
        let boosted = valid.filter { boost($0) != 1 }.map { " \($0)×\(String(format: "%g", boost($0)))" }.joined()
        Log.write("language probs \(summary.joined(separator: " "))\(boosted) -> \(best)")
        return best
    }

    /// Only for comparing in a test (`--segments … --old`).
    static var oldWay = false

    struct WordConfidence { var word: String; var p: Float }
    /// Set on `queue` by each real transcription.
    private var lastRunWords: [WordConfidence] = []
    /// The words of the last finished transcription with how sure Whisper was (0...1). Main thread.
    private(set) var lastWords: [WordConfidence] = []

    /// A piece of a long recording, with times in seconds from the start of `samples`.
    struct Segment { let start: Double; let end: Double; let text: String; var speaker: Int? = nil }

    /// For lectures: transcribes with timestamps. Calls `done` on the main thread.
    func transcribeSegments(samples: [Float], language: String, candidates: [String], prompt: String?,
                            done: @escaping (_ segments: [Segment], _ language: String) -> Void) {
        queue.async {
            let start = Date()
            var (segments, used) = self.runSegments(samples: samples, language: language, candidates: candidates,
                                                    prompt: prompt, timestamps: true)
            // Still stuck on a sentence somewhere? Listen to that part again on its own, more carefully.
            for range in Self.oldWay ? [] : Self.stuckParts(segments).reversed() {
                let from = segments[range.lowerBound].start, to = segments[range.upperBound - 1].end
                let a = max(0, Int(from * 16_000)), b = min(samples.count, Int(to * 16_000))
                guard b - a > 16_000 else { continue }
                let again = self.runSegments(samples: Array(samples[a..<b]) + [Float](repeating: 0, count: 16_000), language: used,
                                             candidates: candidates, prompt: nil, timestamps: true, careful: true).0
                    .map { Segment(start: $0.start + from, end: min(to, $0.end + from), text: $0.text) }
                let better = Self.stuckParts(again).isEmpty && !again.isEmpty
                Log.write("lecture: repeated sentence at \(Int(from))-\(Int(to)) s, listened again: \(better ? "fixed" : "still unclear")")
                // Nothing better: the sentence once, instead of many times.
                let once = segments[range.lowerBound]
                segments.replaceSubrange(range, with: better ? again : [Segment(start: once.start, end: to, text: once.text)])
            }
            Log.write("lecture chunk: \(samples.count / 16000) s of audio in \(Int(Date().timeIntervalSince(start))) s, \(segments.count) segments, lang=\(used)")
            DispatchQueue.main.async { done(segments, used) }
        }
    }

    /// Where the same sentence comes three or more times in a row (Whisper got stuck, nobody talks like that).
    static func stuckParts(_ segments: [Segment]) -> [Range<Int>] {
        let plain = segments.map { $0.text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces) }
        var found: [Range<Int>] = [], i = 0
        while i < plain.count {
            var j = i + 1
            while j < plain.count, plain[j] == plain[i] { j += 1 }
            // A short "no, no, no" or "yeah, yeah" is real: those need more.
            if !plain[i].isEmpty, j - i >= (plain[i].split(separator: " ").count >= 3 ? 3 : 6) { found.append(i..<j) }
            i = j
        }
        return found
    }

    /// Must run on `queue`.
    private func run(samples: [Float], language requested: String, candidates: [String] = ["en"],
                     prompt: String?) -> (String, String) {
        let (segments, used) = runSegments(samples: samples, language: requested, candidates: candidates,
                                           prompt: prompt, timestamps: false)
        return (segments.map(\.text).joined(), used)
    }

    /// Must run on `queue`.
    private func runSegments(samples: [Float], language requested: String, candidates: [String],
                             prompt: String?, timestamps: Bool, preview: Bool = false, careful: Bool = false) -> ([Segment], String) {
        guard let context, samples.count >= 1600 else { return ([], requested) }
        let language = requested == "auto" ? detectLanguage(samples, candidates: candidates) : requested
        var params = whisper_full_default_params(careful ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        if careful { params.beam_search.beam_size = 5 }
        params.n_threads = threads
        params.translate = false
        params.no_context = true
        params.no_timestamps = !timestamps
        params.single_segment = false
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        if preview {
            // (A shorter audio_ctx would be faster but makes large-v3-turbo write gibberish.)
            params.abort_callback = { data in
                guard let data else { return false }
                return Unmanaged<Whisper>.fromOpaque(data).takeUnretainedValue().shouldAbort()
            }
            params.abort_callback_user_data = Unmanaged.passUnretained(self).toOpaque()
        }

        let langC = strdup(language)
        let promptC = prompt.flatMap { $0.isEmpty ? nil : strdup($0) }
        defer {
            free(langC)
            if let promptC { free(promptC) }
        }
        params.language = UnsafePointer(langC)
        params.detect_language = false
        // Each 30-second window would get the text of the one before as a hint. Once a sentence repeats, that hint keeps it
        // repeating and the real words are lost for minutes. So the only hint is your word list, for every window.
        if !Self.oldWay { params.n_max_text_ctx = 0 }
        if let promptC, Self.oldWay {
            params.initial_prompt = UnsafePointer(promptC)
        } else if let promptC {
            params.initial_prompt = UnsafePointer(promptC)
            params.carry_initial_prompt = true
            params.n_max_text_ctx = max(1, whisper_token_count(context, promptC)) + 2
        }

        let status = samples.withUnsafeBufferPointer { buffer in
            whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
        }
        guard status == 0 else {
            Log.write("whisper_full failed: \(status)")
            return ([], language)
        }
        var segments: [Segment] = []
        var words: [WordConfidence] = []
        let eot = whisper_token_eot(context)
        for i in 0..<whisper_full_n_segments(context) {
            // How sure Whisper was of each word (its least sure piece), for "only when unsure" fixes.
            for k in 0..<whisper_full_n_tokens(context, i) {
                guard whisper_full_get_token_id(context, i, k) < eot,
                      let piece = whisper_full_get_token_text(context, i, k).map({ String(cString: $0) }) else { continue }
                // Punctuation ("." after a word) doesn't count towards how sure it was.
                let isPunctuation = piece.trimmingCharacters(in: .whitespaces).allSatisfy { $0.isPunctuation }
                let p = isPunctuation ? 1 : whisper_full_get_token_p(context, i, k)
                if piece.hasPrefix(" ") || words.isEmpty {
                    words.append(WordConfidence(word: piece, p: p))
                } else {
                    words[words.count - 1].word += piece
                    words[words.count - 1].p = min(words[words.count - 1].p, p)
                }
            }
            if let text = whisper_full_get_segment_text(context, i) {
                // Whisper times are in hundredths of a second.
                segments.append(Segment(start: Double(whisper_full_get_segment_t0(context, i)) / 100,
                                        end: Double(whisper_full_get_segment_t1(context, i)) / 100,
                                        text: String(cString: text)))
            }
        }
        let usedLanguage = whisper_lang_str(whisper_full_lang_id(context)).map { String(cString: $0) } ?? language
        if !preview { lastRunWords = words.map { WordConfidence(word: $0.word.trimmingCharacters(in: .whitespaces), p: $0.p) } }
        return (segments, usedLanguage)
    }
}
