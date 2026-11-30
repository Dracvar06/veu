import AVFoundation
import Foundation

/// Records a long talk (a lecture), transcribes it in 5-minute pieces *while* it records,
/// and keeps a Markdown transcript (and optionally the audio) in the lectures folder.
/// Everything stays on this Mac.
final class LectureSession {
    static let chunkSeconds: Double = 5 * 60
    /// A second of silence after each piece helps Whisper finish the last sentence.
    static let endPadding = [Float](repeating: 0, count: 16_000)

    let started = Date()
    let baseName: String
    let transcriptURL: URL
    let audioURL: URL?

    private let whisper: Whisper
    private let prefs = Prefs.shared
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var audioFile: AVAudioFile?
    private var buffer: [Float] = []
    private let lock = NSLock()
    private var chunkStart: Double = 0        // seconds of kept audio before the current buffer
    private var pending = 0                   // chunks still being transcribed
    private var segments: [Whisper.Segment] = []
    private var languages: [String: Int] = [:]
    private var stopped = false
    private var activity: NSObjectProtocol?
    private var onFinished: ((URL) -> Void)?

    private(set) var level: Float = 0
    var paused = false

    /// Seconds of audio kept so far (pauses don't count).
    var recordedSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return chunkStart + Double(buffer.count) / 16_000
    }

    init(whisper: Whisper) throws {
        self.whisper = whisper
        let folder = Prefs.shared.lectureFolderURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        var name = "Lecture \(f.string(from: started))"
        var n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".md").path) {
            name = "Lecture \(f.string(from: started)) (\(n))"
            n += 1
        }
        baseName = name
        transcriptURL = folder.appendingPathComponent(name + ".md")
        audioURL = Prefs.shared.keepLectureAudio ? folder.appendingPathComponent(name + ".m4a") : nil
    }

    // MARK: Recording

    func start() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw NSError(domain: "Veu", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input"])
        }
        converter = AVAudioConverter(from: format, to: AudioRecorder.targetFormat)
        if let audioURL {
            // Small AAC file: about 25 MB per hour.
            audioFile = try AVAudioFile(forWriting: audioURL, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, _ in self?.append(buf) }
        engine.prepare()
        try engine.start()
        self.engine = engine
        // Don't let the Mac fall asleep in the middle of a lecture.
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Recording a lecture")
        writeTranscript(final: false)
        Log.write("lecture started")
    }

    private func append(_ buf: AVAudioPCMBuffer) {
        if paused { level = 0; return }
        guard let samples = AudioRecorder.convert(buf, with: converter), !samples.isEmpty else { return }
        var sum: Float = 0
        for s in samples { sum += s * s }
        level = min(1, (sum / Float(samples.count)).squareRoot() * 12)
        if let audioFile, let out = AVAudioPCMBuffer(pcmFormat: AudioRecorder.targetFormat,
                                                     frameCapacity: AVAudioFrameCount(samples.count)) {
            out.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { out.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try? audioFile.write(from: out)
        }
        lock.lock()
        buffer.append(contentsOf: samples)
        let full = Double(buffer.count) / 16_000 >= Self.chunkSeconds
        lock.unlock()
        if full { DispatchQueue.main.async { self.cutChunk(final: false) } }
    }

    /// Stops recording; the transcript is finished once the last piece is transcribed.
    func stop(finished: @escaping (URL) -> Void) {
        guard !stopped else { return }
        stopped = true
        onFinished = finished
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        audioFile = nil  // closes the file
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        cutChunk(final: true)
    }

    /// Throws the recording away (Esc).
    func discard() {
        stopped = true
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        audioFile = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        try? FileManager.default.removeItem(at: transcriptURL)
        if let audioURL { try? FileManager.default.removeItem(at: audioURL) }
    }

    // MARK: Transcribing in pieces

    /// Cuts the buffer at a quiet moment near its end and sends that piece to Whisper.
    private func cutChunk(final: Bool) {
        lock.lock()
        if !final, Double(buffer.count) / 16_000 < Self.chunkSeconds {  // already cut
            lock.unlock()
            return
        }
        var cut = buffer.count
        if !final { cut = Self.quietestPoint(in: buffer, searchLast: 15 * 16_000) }
        let piece = Array(buffer[0..<cut])
        buffer.removeFirst(cut)
        let offset = chunkStart
        chunkStart += Double(cut) / 16_000
        lock.unlock()

        guard AudioRecorder.rms(piece) > 0.001 || final else { return }
        pending += 1
        let prompt = prefs.whisperPrompt
        whisper.transcribeSegments(samples: piece + Self.endPadding, language: prefs.language, candidates: prefs.autoLanguages,
                                   prompt: prompt) { found, language in  // strong: the session must outlive Stop until its last piece is written
            self.pending -= 1
            let kept = found.compactMap { s -> Whisper.Segment? in
                let text = self.prefs.applyFixes(TextCleaner.clean(s.text, removeFillers: self.prefs.removeFillers,
                                                                   capitalize: false))
                guard !text.isEmpty, !Self.isSilenceWord(text) else { return nil }
                return Whisper.Segment(start: s.start + offset, end: s.end + offset, text: text)
            }
            self.segments.append(contentsOf: kept)
            self.segments.sort { $0.start < $1.start }
            if !kept.isEmpty { self.languages[language, default: 0] += kept.count }
            let done = self.stopped && self.pending == 0
            self.writeTranscript(final: done)
            if done { self.onFinished?(self.transcriptURL) }
        }
    }

    /// Words Whisper invents on its own from silence or noise ("you", "Thank you.").
    static func isSilenceWord(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        return ["you", "thank you", "thanks", "bye", "so", "okay", "gràcies", "gracias", "adéu", "adiós"].contains(t)
    }

    /// Index of the quietest half second within the last `searchLast` samples.
    static func quietestPoint(in samples: [Float], searchLast: Int) -> Int {
        let window = 8_000
        let from = max(0, samples.count - searchLast)
        var best = samples.count
        var bestEnergy = Float.greatestFiniteMagnitude
        var i = from
        while i + window <= samples.count {
            var e: Float = 0
            for j in i..<(i + window) { e += samples[j] * samples[j] }
            if e < bestEnergy { bestEnergy = e; best = i + window / 2 }
            i += window / 2
        }
        return best
    }

    // MARK: The transcript file

    private func writeTranscript(final: Bool) {
        let dateF = DateFormatter()
        dateF.dateFormat = "yyyy-MM-dd"
        let timeF = DateFormatter()
        timeF.dateFormat = "HH:mm"
        let longF = DateFormatter()
        longF.dateStyle = .long
        let language = languages.max { $0.value < $1.value }?.key ?? "?"
        var md = """
            ---
            date: \(dateF.string(from: started))
            time: "\(timeF.string(from: started))"
            duration: "\(Self.clock(recordedSeconds))"
            language: \(language)
            """
        if let audioURL { md += "\naudio: \"\(audioURL.lastPathComponent)\"" }
        md += """

            transcribed: on this Mac with Veu (Whisper large-v3-turbo)
            ---

            # Lecture, \(longF.string(from: started)), \(timeF.string(from: started))

            """
        if !final { md += "\n> Recording… this file fills in every few minutes.\n" }
        // Paragraphs of about a minute, each starting with its time.
        var paragraph = ""
        var paragraphStart = 0.0
        for s in segments {
            if paragraph.isEmpty { paragraphStart = s.start }
            paragraph += (paragraph.isEmpty ? "" : " ") + s.text
            if s.end - paragraphStart >= 60, ".?!".contains(paragraph.last ?? " ") {
                md += "\n**[\(Self.clock(paragraphStart))]** \(paragraph)\n"
                paragraph = ""
            }
        }
        if !paragraph.isEmpty { md += "\n**[\(Self.clock(paragraphStart))]** \(paragraph)\n" }
        try? md.write(to: transcriptURL, atomically: true, encoding: .utf8)
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: For the test mode

    /// Transcribes an existing recording the same way (used by `Veu --lecture file`).
    static func transcribeFile(_ url: URL, whisper: Whisper, done: @escaping ([Whisper.Segment]) -> Void) {
        guard let samples = try? AudioRecorder.readFile(url) else { return done([]) }
        var all: [Whisper.Segment] = []
        var offset = 0
        var chunks: [(Int, [Float])] = []
        while offset < samples.count {
            var end = min(samples.count, offset + Int(chunkSeconds * 16_000))
            if end < samples.count {
                end = offset + quietestPoint(in: Array(samples[offset..<end]), searchLast: 15 * 16_000)
            }
            chunks.append((offset, Array(samples[offset..<end])))
            offset = end
        }
        var remaining = chunks.count
        for (start, piece) in chunks {
            whisper.transcribeSegments(samples: piece + Self.endPadding, language: Prefs.shared.language,
                                       candidates: Prefs.shared.autoLanguages, prompt: Prefs.shared.whisperPrompt) { segs, _ in
                let shift = Double(start) / 16_000
                all += segs.compactMap {
                    let text = TextCleaner.clean($0.text, capitalize: false)
                    guard !text.isEmpty, !isSilenceWord(text) else { return nil }
                    return Whisper.Segment(start: $0.start + shift, end: $0.end + shift, text: text)
                }
                remaining -= 1
                if remaining == 0 { done(all.sorted { $0.start < $1.start }) }
            }
        }
    }
}
