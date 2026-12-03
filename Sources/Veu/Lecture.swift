import AVFoundation
import Foundation

/// Records a long talk (a lecture), transcribes it in 5-minute pieces *while* it records,
/// and keeps a Markdown transcript (and optionally the audio) in the lectures folder.
/// Everything stays on this Mac.
///
/// Built so a class is never lost:
/// - the audio goes to disk as it's recorded, in a format that stays readable even if Veu is
///   killed (.caf; turned into a small .m4a at the end),
/// - the transcript file is rewritten after every piece,
/// - closing the lid pauses the lecture (what was said so far is transcribed first),
/// - the microphone is restarted if macOS stops it (waking up, AirPods connecting),
/// - an unfinished lecture is finished from its audio the next time Veu opens.
final class LectureSession {
    static let chunkSeconds: Double = 5 * 60
    /// A second of silence after each piece helps Whisper finish the last sentence.
    static let endPadding = [Float](repeating: 0, count: 16_000)
    /// Marks a transcript that isn't finished yet (used to find lectures to recover).
    static let unfinishedMarker = "> Recording… this file fills in every few minutes."

    let started: Date
    let baseName: String
    let transcriptURL: URL
    /// Where the audio is written while recording (always, so nothing can be lost).
    let workingAudioURL: URL
    /// The final small audio file, if you keep the audio.
    let finalAudioURL: URL?

    private let whisper: Whisper
    private let prefs = Prefs.shared
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var configObserver: NSObjectProtocol?
    private var audioFile: AVAudioFile?
    private var buffer: [Float] = []
    private let lock = NSLock()
    private var chunkStart: Double = 0        // seconds of kept audio before the current buffer
    private var pending = 0                   // pieces still being transcribed
    private var segments: [Whisper.Segment] = []
    private var notes: [(at: Double, text: String)] = []
    private var languages: [String: Int] = [:]
    private var stopped = false
    private var activity: NSObjectProtocol?
    private var onFinished: ((URL) -> Void)?
    private var asleepSince: Date?

    private(set) var level: Float = 0
    var paused = false
    /// True after the Mac slept: paused until you choose Resume or Stop.
    private(set) var pausedBySleep = false

    /// Seconds of audio kept so far (pauses don't count).
    var recordedSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return chunkStart + Double(buffer.count) / 16_000
    }

    init(whisper: Whisper) throws {
        self.whisper = whisper
        started = Date()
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
        workingAudioURL = folder.appendingPathComponent(name + " (recording).caf")
        finalAudioURL = Prefs.shared.keepLectureAudio ? folder.appendingPathComponent(name + ".m4a") : nil
    }

    // MARK: Recording

    func start() throws {
        // Plain 16-bit audio in CAF (about 115 MB per hour while recording): unlike compressed
        // audio, it stays readable even if Veu is killed mid-class. Compressed to .m4a at the end.
        audioFile = try AVAudioFile(forWriting: workingAudioURL, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        try startEngine()
        // Don't let the Mac fall asleep by itself during a lecture (closing the lid still works).
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Recording a lecture")
        writeTranscript(final: false)
        Log.write("lecture started")
    }

    /// When the microphone last gave real sound (exact silence doesn't count). Under `lock`.
    private var lastSound = Date()
    private var watchdog: Timer?

    private func startEngine() throws {
        lock.lock(); lastSound = Date(); lock.unlock()
        if watchdog == nil {
            // Safety net: no sound at all for 3 s (macOS didn't hand the microphone over) -> restart it.
            watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self, !self.stopped, !self.paused else { return }
                self.lock.lock(); let quiet = Date().timeIntervalSince(self.lastSound); self.lock.unlock()
                if quiet > 3 { self.restartEngine(reason: "no sound from the microphone") }
            }
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw NSError(domain: "Veu", code: 1, userInfo: [NSLocalizedDescriptionKey: L("No microphone input")])
        }
        converter = AVAudioConverter(from: format, to: AudioRecorder.targetFormat)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, _ in self?.append(buf) }
        engine.prepare()
        try engine.start()
        self.engine = engine
        // macOS stops the engine when the microphone changes (AirPods connect, headphones unplugged):
        // start it again with the new microphone.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restartEngine(reason: "microphone changed")
        }
    }

    private func stopEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    func restartEngine(reason: String) {
        guard !stopped else { return }
        stopEngine()
        do {
            try startEngine()
            Log.write("lecture microphone restarted (\(reason))")
        } catch {
            // Try again shortly (the microphone may not be ready yet right after waking).
            Log.write("lecture microphone restart failed (\(reason)): \(error.localizedDescription)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.engine == nil { self?.restartEngine(reason: "retry") }
            }
        }
    }

    private func append(_ buf: AVAudioPCMBuffer) {
        if paused { level = 0; return }
        guard let samples = AudioRecorder.convert(buf, with: converter), !samples.isEmpty else { return }
        if samples.contains(where: { $0 != 0 }) { lock.lock(); lastSound = Date(); lock.unlock() }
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
        if full { DispatchQueue.main.async { self.cutChunk(force: false) } }
    }

    // MARK: Sleep (closing the lid)

    /// The Mac is about to sleep: pause, and start transcribing everything recorded so far.
    func willSleep() {
        guard !stopped, asleepSince == nil else { return }
        asleepSince = Date()
        paused = true
        pausedBySleep = true
        cutChunk(force: true)
        writeTranscript(final: false)
        Log.write("lecture paused: Mac going to sleep")
    }

    /// The Mac woke up: note the gap, get the microphone back, stay paused until you choose.
    func didWake() {
        guard !stopped, let since = asleepSince else { return }
        asleepSince = nil
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        notes.append((recordedSeconds, Lf("Paused: the Mac was asleep from %@ to %@.", f.string(from: since), f.string(from: Date()))))
        writeTranscript(final: false)
        restartEngine(reason: "woke up")
    }

    func resume() {
        lock.lock(); lastSound = Date(); lock.unlock()
        paused = false
        pausedBySleep = false
    }

    // MARK: Stopping

    /// Stops recording; the transcript is finished once the last piece is transcribed.
    func stop(finished: @escaping (URL) -> Void) {
        guard !stopped else { return }
        stopped = true
        watchdog?.invalidate()
        onFinished = finished
        stopEngine()
        audioFile = nil  // closes the working audio file
        if prefs.lectureSpeakers {
            // The working audio goes away once it's converted: keep hold of it under another name until the voices are done.
            let held = FileManager.default.temporaryDirectory.appendingPathComponent("veu-voices-\(UUID().uuidString).caf")
            if (try? FileManager.default.linkItem(at: workingAudioURL, to: held)) != nil
                || (try? FileManager.default.copyItem(at: workingAudioURL, to: held)) != nil { heldAudio = held }
        }
        finishAudio()
        cutChunk(force: true)
        if pending == 0 { finish() }
    }

    private var heldAudio: URL?

    private func finish() {
        writeTranscript(final: true)
        if let audio = heldAudio {  // the transcript is safe already: now who said what
            heldAudio = nil
            return Speakers.label(segments, audio: audio) { labelled in
                try? FileManager.default.removeItem(at: audio)
                self.segments = labelled
                self.finish()
            }
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        Log.write("lecture saved: \(Self.clock(recordedSeconds)), \(segments.count) segments")
        onFinished?(transcriptURL)
        onFinished = nil
    }

    /// Turns the working .caf into the small .m4a you keep, or removes it if you don't keep audio.
    private func finishAudio() {
        Self.finishAudio(working: workingAudioURL, final: finalAudioURL)
    }

    static func finishAudio(working: URL, final: URL?) {
        guard let final else {
            try? FileManager.default.removeItem(at: working)
            return
        }
        let asset = AVURLAsset(url: working)
        // The phone's audio is already compressed: only wrapped, not compressed a second time.
        let preset = working.pathExtension == "aac" ? AVAssetExportPresetPassthrough : AVAssetExportPresetAppleM4A
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { return }
        try? FileManager.default.removeItem(at: final)
        export.outputURL = final
        export.outputFileType = .m4a
        export.exportAsynchronously {
            if export.status == .completed {
                try? FileManager.default.removeItem(at: working)
            } else {
                // Keep the .caf: it plays in QuickTime too, nothing is lost.
                Log.write("lecture audio: kept .caf (\(export.error?.localizedDescription ?? "export failed"))")
            }
        }
    }

    /// Throws the recording away (only from the menu, after confirming).
    func discard() {
        stopped = true
        watchdog?.invalidate()
        stopEngine()
        audioFile = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        try? FileManager.default.removeItem(at: transcriptURL)
        try? FileManager.default.removeItem(at: workingAudioURL)
    }

    // MARK: Transcribing in pieces

    /// Sends recorded audio to Whisper: normally every 5 minutes (cut at a quiet moment);
    /// with `force`, everything recorded so far (stopping, or the lid closing).
    private func cutChunk(force: Bool) {
        lock.lock()
        if !force, Double(buffer.count) / 16_000 < Self.chunkSeconds {  // already cut
            lock.unlock()
            return
        }
        var cut = buffer.count
        if !force { cut = Self.quietestPoint(in: buffer, searchLast: 15 * 16_000) }
        let piece = Array(buffer[0..<cut])
        buffer.removeFirst(cut)
        let offset = chunkStart
        chunkStart += Double(cut) / 16_000
        lock.unlock()

        guard piece.count > 8_000, AudioRecorder.rms(piece) > 0.001 else { return }
        pending += 1
        whisper.transcribeSegments(samples: piece + Self.endPadding, language: prefs.language,
                                   candidates: prefs.autoLanguages, prompt: prefs.whisperPrompt) { found, language in
            // Strong reference on purpose: the session must outlive Stop until its last piece is written.
            self.pending -= 1
            let kept = Self.tidy(found, shift: offset, prefs: self.prefs)
            self.segments.append(contentsOf: kept)
            self.segments.sort { $0.start < $1.start }
            if !kept.isEmpty { self.languages[language, default: 0] += kept.count }
            if self.stopped && self.pending == 0 { self.finish() } else { self.writeTranscript(final: false) }
        }
    }

    static func tidy(_ found: [Whisper.Segment], shift: Double, prefs: Prefs) -> [Whisper.Segment] {
        found.compactMap { s in
            let text = prefs.applyFixes(TextCleaner.clean(s.text, removeFillers: prefs.removeFillers, capitalize: false))
            guard !text.isEmpty, !isSilenceWord(text) else { return nil }
            return Whisper.Segment(start: s.start + shift, end: s.end + shift, text: text)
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
        let language = languages.max { $0.value < $1.value }?.key ?? "?"
        let md = Self.render(started: started, duration: recordedSeconds, language: language,
                             audioName: finalAudioURL?.lastPathComponent, segments: segments, notes: notes, final: final)
        try? md.write(to: transcriptURL, atomically: true, encoding: .utf8)
    }

    static func render(started: Date, duration: Double, language: String, audioName: String?,
                       segments: [Whisper.Segment], notes: [(at: Double, text: String)], final: Bool,
                       recovered: Bool = false, fromPhone: Bool = false) -> String {
        let dateF = DateFormatter()
        dateF.dateFormat = "yyyy-MM-dd"
        let timeF = DateFormatter()
        timeF.dateFormat = "HH:mm"
        let longF = DateFormatter()
        longF.dateStyle = .long
        let heading = Lf("# Lecture, %@, %@", longF.string(from: started), timeF.string(from: started))
        var md = """
            ---
            date: \(dateF.string(from: started))
            time: "\(timeF.string(from: started))"
            duration: "\(clock(duration))"
            language: \(language)
            """
        if let audioName { md += "\naudio: \"\(audioName)\"" }
        if fromPhone { md += "\n\(phoneMark)" }
        md += """

            transcribed: on this Mac with Veu (Whisper large-v3-turbo)
            ---

            \(heading)

            """
        if !final { md += "\n\(unfinishedMarker)\n" }
        if recovered { md += "\n> " + L("Finished from the saved audio after Veu was closed during the lecture.") + "\n" }
        // Paragraphs of about a minute, each starting with its time; notes (like sleep) in between.
        var pendingNotes = notes.sorted { $0.at < $1.at }
        var paragraph = ""
        var paragraphStart = 0.0
        var speaker: Int?
        func flush() {
            let who = speaker.map { "**" + Lf("Speaker %@:", String($0)) + "** " } ?? ""
            if !paragraph.isEmpty { md += "\n**[\(clock(paragraphStart))]** \(who)\(paragraph)\n" }
            paragraph = ""
        }
        for s in segments {
            while let note = pendingNotes.first, note.at <= s.start {
                flush()
                md += "\n*\(note.text)*\n"
                pendingNotes.removeFirst()
            }
            if s.speaker != speaker { flush() }
            speaker = s.speaker
            if paragraph.isEmpty { paragraphStart = s.start }
            paragraph += (paragraph.isEmpty ? "" : " ") + s.text
            if s.end - paragraphStart >= 60, ".?!".contains(paragraph.last ?? " ") { flush() }
        }
        flush()
        for note in pendingNotes { md += "\n*\(note.text)*\n" }
        return md
    }

    /// The transcript without its header, for copying.
    static func plainText(of transcript: URL) -> String {
        guard var text = try? String(contentsOf: transcript, encoding: .utf8) else { return "" }
        if text.hasPrefix("---"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) {
            text = String(text[end.upperBound...])
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix(">") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Continuing a lecture (you stopped and started again a few minutes later)

    /// Adds a just-finished `part` to the end of the lecture `previous`: the text with its times
    /// moved on (so they match the joined audio), a note for the gap, and the audio appended.
    /// The part's own files go to the Trash once everything is joined. `done(true)` on success.
    static func join(part: URL, into previous: URL, gapFrom: Date, gapTo: Date,
                     done: @escaping (Bool) -> Void) {
        let folder = previous.deletingLastPathComponent()
        let partAudio = folder.appendingPathComponent(part.deletingPathExtension().lastPathComponent + ".m4a")
        let partWorking = folder.appendingPathComponent(part.deletingPathExtension().lastPathComponent + " (recording).caf")
        let prevAudio = folder.appendingPathComponent(previous.deletingPathExtension().lastPathComponent + ".m4a")
        // The part's audio is still being converted for a moment after the text is ready.
        waitUntil({ !FileManager.default.fileExists(atPath: partWorking.path) }, timeout: 120) {
            Task {
                let hasAudio = FileManager.default.fileExists(atPath: partAudio.path)
                    && FileManager.default.fileExists(atPath: prevAudio.path)
                // Where the part starts in the joined lecture: the length of what's there already.
                var offset = headerDuration(of: previous) ?? 0
                if hasAudio, let d = try? await AVURLAsset(url: prevAudio).load(.duration), d.seconds > 0 {
                    offset = d.seconds
                }
                let partLength = headerDuration(of: part) ?? 0
                guard let text = joinedTranscript(previous: previous, part: part, offset: offset,
                                                  total: offset + partLength, gapFrom: gapFrom, gapTo: gapTo)
                else { return await MainActor.run { done(false) } }
                if hasAudio {
                    guard await joinAudio(prevAudio, partAudio) else {
                        Log.write("lecture continue: couldn't join the audio; kept the parts separate")
                        return await MainActor.run { done(false) }
                    }
                }
                do {
                    try text.write(to: previous, atomically: true, encoding: .utf8)
                } catch {
                    return await MainActor.run { done(false) }
                }
                for url in [part, partAudio] where FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                Log.write("lecture continued: \(part.lastPathComponent) joined at \(clock(offset))")
                await MainActor.run { done(true) }
            }
        }
    }

    private static func waitUntil(_ condition: @escaping () -> Bool, timeout: Double, then: @escaping () -> Void) {
        if condition() || timeout <= 0 { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { waitUntil(condition, timeout: timeout - 0.5, then: then) }
    }

    /// The "duration" in a transcript's header, in seconds.
    static func headerDuration(of transcript: URL) -> Double? {
        guard let text = try? String(contentsOf: transcript, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("duration: ") }) else { return nil }
        return seconds(line.dropFirst("duration: ".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" ")))
    }

    /// "1:02:03" or "02:03" -> seconds.
    static func seconds(_ clock: String) -> Double? {
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The previous lecture's file with the part added at the end (header updated), or nil.
    static func joinedTranscript(previous: URL, part: URL, offset: Double, total: Double,
                                 gapFrom: Date, gapTo: Date) -> String? {
        guard var head = try? String(contentsOf: previous, encoding: .utf8),
              let partText = try? String(contentsOf: part, encoding: .utf8),
              let bodyStart = partText.range(of: "\n# ")?.upperBound,
              let lineEnd = partText[bodyStart...].firstIndex(of: "\n") else { return nil }
        var body = String(partText[lineEnd...])
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("> ") }  // the part's own notes ("finished from the saved audio")
            .joined(separator: "\n")
        // Move every **[mm:ss]** on by `offset`.
        let regex = try! NSRegularExpression(pattern: #"\*\*\[((?:\d+:)?\d+:\d+)\]\*\*"#)
        let ns = body as NSString
        var shifted = ""
        var last = 0
        for m in regex.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            shifted += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let t = seconds(ns.substring(with: m.range(at: 1))) ?? 0
            shifted += "**[\(clock(offset + t))]**"
            last = m.range.location + m.range.length
        }
        shifted += ns.substring(from: last)
        body = shifted.trimmingCharacters(in: .whitespacesAndNewlines)
        // Header: the new length, and how many parts it's made of.
        var lines = head.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.hasPrefix("duration: ") }) { lines[i] = "duration: \"\(clock(total))\"" }
        if let i = lines.firstIndex(where: { $0.hasPrefix("parts: ") }) {
            lines[i] = "parts: \((Int(lines[i].dropFirst(7)) ?? 1) + 1)"
        } else if let i = lines.firstIndex(where: { $0.hasPrefix("transcribed: ") }) {
            lines.insert("parts: 2", at: i + 1)
        }
        head = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let timeF = DateFormatter()
        timeF.dateFormat = "HH:mm"
        let gap = Lf("Not recorded from %@ to %@.", timeF.string(from: gapFrom), timeF.string(from: gapTo))
            // Each part numbers its own voices.
            + (body.contains("]** **" + L("Speaker %@:").prefix(4)) ? " " + L("Speaker numbers start again here.") : "")
        return head + "\n\n> " + gap + "\n\n" + body + "\n"
    }

    /// Appends `second` to the audio file `first` (replacing it). False if anything fails;
    /// `first` is only replaced once the joined file is complete.
    static func joinAudio(_ first: URL, _ second: URL) async -> Bool {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
        var at = CMTime.zero
        for url in [first, second] {
            let asset = AVURLAsset(url: url)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let duration = try? await asset.load(.duration),
                  (try? track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: at)) != nil
            else { return false }
            at = at + duration
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else { return false }
        let joined = first.deletingLastPathComponent().appendingPathComponent(".joining " + first.lastPathComponent)
        try? FileManager.default.removeItem(at: joined)
        export.outputURL = joined
        export.outputFileType = .m4a
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in export.exportAsynchronously { c.resume() } }
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: joined)
            return false
        }
        do {
            _ = try FileManager.default.replaceItemAt(first, withItemAt: joined)
            return true
        } catch {
            try? FileManager.default.removeItem(at: joined)
            return false
        }
    }

    // MARK: Recovery (Veu was closed or crashed during a lecture)

    /// Puts a recording from the phone in the lectures folder, with a transcript that still has to be written. Returns that transcript.
    /// The audio comes as it was recorded and is only wrapped into an .m4a when it's transcribed, so nothing can be lost on the way.
    static func adopt(phoneAudio: URL, started: Date) -> URL? {
        let folder = Prefs.shared.lectureFolderURL, files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        let first = "Lecture \(f.string(from: started))"
        var name = first, n = 2
        while files.fileExists(atPath: folder.appendingPathComponent(name + ".md").path) { name = "\(first) (\(n))"; n += 1 }
        let transcript = folder.appendingPathComponent(name + ".md")
        do {
            try files.moveItem(at: phoneAudio, to: folder.appendingPathComponent(name + " (phone).aac"))
            try "---\n\(phoneMark)\n---\n\n\(unfinishedMarker)\n".write(to: transcript, atomically: true, encoding: .utf8)
            return transcript
        } catch {
            Log.write("phone: couldn't save: \(error.localizedDescription)")
            return nil
        }
    }
    static let phoneMark = "recorded: on the phone"

    /// Lectures whose transcript never got finished, with the audio to finish them from.
    static func unfinished(in folder: URL) -> [(transcript: URL, audio: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }.compactMap { md in
            guard let text = try? String(contentsOf: md, encoding: .utf8), text.contains(unfinishedMarker) else { return nil }
            let base = md.deletingPathExtension().lastPathComponent
            let candidates = [base + " (recording).caf", base + " (phone).aac", base + ".m4a"].map { folder.appendingPathComponent($0) }
            guard let audio = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
            return (md, audio)
        }
    }

    /// Re-transcribes the whole saved audio and writes a finished transcript.
    static func recover(transcript: URL, audio: URL, whisper: Whisper, done: @escaping (URL) -> Void) {
        Log.write("lecture recovery started: \(transcript.lastPathComponent)")
        transcribe(audio, whisper: whisper) { segments, language, duration in
            // Never replace a transcript with less than it has: if the audio can't be read,
            // leave everything as it is (and try again next time).
            guard duration > 1 else {
                Log.write("lecture recovery: couldn't read \(audio.lastPathComponent); left untouched")
                return done(transcript)
            }
            let base = transcript.deletingPathExtension().lastPathComponent
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH-mm"
            let started = f.date(from: String(base.dropFirst("Lecture ".count).prefix(16)))
                ?? ((try? transcript.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date())
            let keep = Prefs.shared.keepLectureAudio
            let fromPhone = (try? String(contentsOf: transcript, encoding: .utf8))?.contains(phoneMark) == true
            let temporary = audio.pathExtension != "m4a"
            let finalAudio = temporary
                ? (keep ? transcript.deletingLastPathComponent().appendingPathComponent(base + ".m4a") : nil)
                : audio
            let md = render(started: started, duration: duration, language: language,
                            audioName: finalAudio?.lastPathComponent, segments: segments, notes: [], final: true,
                            recovered: !fromPhone, fromPhone: fromPhone)
            try? md.write(to: transcript, atomically: true, encoding: .utf8)
            if temporary { finishAudio(working: audio, final: finalAudio) }
            Log.write("lecture recovered: \(clock(duration)), \(segments.count) segments")
            done(transcript)
        }
    }

    /// Writes a finished lecture's transcript again from its audio (better words, or speakers added later).
    /// The old one goes to the Trash. `done(false)`: nothing was changed.
    static func redo(transcript: URL, whisper: Whisper, speakers: Bool = Prefs.shared.lectureSpeakers, done: @escaping (Bool) -> Void) {
        let base = transcript.deletingPathExtension().lastPathComponent
        let audio = transcript.deletingLastPathComponent().appendingPathComponent(base + ".m4a")
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        guard FileManager.default.fileExists(atPath: audio.path),
              let started = f.date(from: String(base.dropFirst("Lecture ".count).prefix(16))) else { return done(false) }
        // "Not recorded from 11:20 to 11:24" and the like stay, where they were.
        let notes = keptNotes(in: transcript)
        transcribe(audio, whisper: whisper, speakers: speakers) { segments, language, duration in
            guard duration > 1, !segments.isEmpty else { return done(false) }
            let md = render(started: started, duration: duration, language: language, audioName: audio.lastPathComponent,
                            segments: segments, notes: notes, final: true)
            do {
                try FileManager.default.trashItem(at: transcript, resultingItemURL: nil)
                try md.write(to: transcript, atomically: true, encoding: .utf8)
                Log.write("lecture transcribed again: \(base)")
                done(true)
            } catch {
                Log.write("lecture transcribe again: \(error.localizedDescription)")
                done(false)
            }
        }
    }

    /// The lines between paragraphs that aren't speech, with the time of the paragraph that follows.
    static func keptNotes(in transcript: URL) -> [(at: Double, text: String)] {
        guard let text = try? String(contentsOf: transcript, encoding: .utf8) else { return [] }
        var waiting: [String] = [], notes: [(at: Double, text: String)] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("**["), let end = line.range(of: "]**") {
                let at = seconds(String(line[line.index(line.startIndex, offsetBy: 3)..<end.lowerBound])) ?? 0
                notes += waiting.map { (at, $0) }
                waiting = []
            } else if line.hasPrefix("> ") {
                waiting.append(String(line.dropFirst(2)))
            } else if line.hasPrefix("*"), line.hasSuffix("*"), !line.hasPrefix("**"), line.count > 2 {
                waiting.append(String(line.dropFirst().dropLast()))
            }
        }
        return notes
    }

    /// `transcribeFile`, plus the speakers if you want them.
    private static func transcribe(_ audio: URL, whisper: Whisper, speakers: Bool = Prefs.shared.lectureSpeakers,
                                   done: @escaping (_ segments: [Whisper.Segment], _ language: String, _ duration: Double) -> Void) {
        transcribeFile(audio, whisper: whisper) { segments, language, duration in
            guard speakers, !segments.isEmpty else { return done(segments, language, duration) }
            Speakers.label(segments, audio: audio) { done($0, language, duration) }
        }
    }

    /// Transcribes an existing recording in 5-minute pieces (recovery, and `Veu --lecture file`).
    static func transcribeFile(_ url: URL, whisper: Whisper,
                               done: @escaping (_ segments: [Whisper.Segment], _ language: String, _ duration: Double) -> Void) {
        // Reading an hour of audio takes a moment: not on the main thread, where Veu would stand still.
        DispatchQueue.global(qos: .userInitiated).async {
            let samples = (try? AudioRecorder.readFile(url)) ?? []
            DispatchQueue.main.async { transcribeSamples(samples, whisper: whisper, done: done) }
        }
    }

    private static func transcribeSamples(_ samples: [Float], whisper: Whisper,
                                          done: @escaping (_ segments: [Whisper.Segment], _ language: String, _ duration: Double) -> Void) {
        guard !samples.isEmpty else { return done([], "?", 0) }
        let duration = Double(samples.count) / 16_000
        var chunks: [(Int, [Float])] = []
        var offset = 0
        while offset < samples.count {
            var end = min(samples.count, offset + Int(chunkSeconds * 16_000))
            if end < samples.count {
                end = offset + quietestPoint(in: Array(samples[offset..<end]), searchLast: 15 * 16_000)
            }
            chunks.append((offset, Array(samples[offset..<end])))
            offset = end
        }
        var all: [Whisper.Segment] = []
        var languages: [String: Int] = [:]
        // One piece after the other, so a dictation can go in between.
        func next() {
            guard !chunks.isEmpty else {
                return done(all.sorted { $0.start < $1.start }, languages.max { $0.value < $1.value }?.key ?? "?", duration)
            }
            let (start, piece) = chunks.removeFirst()
            whisper.transcribeSegments(samples: piece + endPadding, language: Prefs.shared.language,
                                       candidates: Prefs.shared.autoLanguages, prompt: Prefs.shared.whisperPrompt) { segs, lang in
                let kept = tidy(segs, shift: Double(start) / 16_000, prefs: Prefs.shared)
                all += kept
                if !kept.isEmpty { languages[lang, default: 0] += kept.count }
                next()
            }
        }
        next()
    }
}
