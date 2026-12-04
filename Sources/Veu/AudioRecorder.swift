import AVFoundation
import Foundation

/// Records the microphone and converts it to what whisper wants: 16 kHz, mono, Float32.
/// The microphone is only open while recording (the orange dot shows only then).
final class AudioRecorder {
    static let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                            channels: 1, interleaved: false)!

    /// The microphone as it is (starts instantly).
    private var engine: AVAudioEngine?
    /// The microphone with Apple's echo cancellation. It's only used when it was set up beforehand (`spareEcho`): setting it up while
    /// the normal microphone records makes macOS stop that one for 1-3 s (2026-12-03: the first words were lost).
    private var echoEngine: AVAudioEngine?
    private var useEcho = false
    /// Echo cancellation already set up but not running (the mic stays off), so it starts
    /// in about a third of a second instead of a second and a half.
    private var spareEcho: AVAudioEngine?
    private var preparingEcho = false
    /// Echo cancellation is created and freed here, one at a time. Two at once lock each other inside macOS for good,
    /// and then everything that touches the microphone waits forever (2026-12-03: quick F5 presses froze Veu).
    private static let echoQueue = DispatchQueue(label: "veu.echo", qos: .userInitiated)
    private var spareObserver: NSObjectProtocol?
    /// Bumped on every start/stop so a slow echo start that arrives too late is thrown away.
    private var generation = 0
    private var samples: [Float] = []
    private let lock = NSLock()
    /// When the microphone last gave real sound (not exact silence). Read under `lock`.
    private var lastSound = Date()
    private var watchdog: Timer?
    /// When this recording was asked for, until its first real sound (for the log). Under `lock`.
    private var waitingSince: Date?
    private var configObserver: NSObjectProtocol?
    /// Between start() and stop(), even while the microphone is being restarted.
    private var active = false

    /// Latest loudness, 0...1, for the little level meter.
    private(set) var level: Float = 0

    var isRecording: Bool { engine != nil || echoEngine != nil }
    /// While paused the microphone stays open but nothing is kept.
    var paused = false

    var hasPreparedEcho: Bool { spareEcho != nil }

    /// True while recording through echo cancellation.
    var isUsingEcho: Bool { echoEngine != nil }

    func start() throws {
        stopEngines()
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        level = 0
        paused = false
        lock.lock(); lastSound = Date(); waitingSince = Date(); lock.unlock()
        active = true
        startWatchdog()
        // While echo cancellation is set up, macOS gives every other microphone in Veu pure
        // silence. So when it's ready, record through it (it starts in ~20 ms).
        if let spare = takeSpare() {
            do {
                echoEngine = try makeEngine(echo: true, gen: generation, reuse: spare)
                useEcho = true
                return
            } catch {
                Log.write("prepared echo cancellation failed: \(error.localizedDescription)")
            }
        }
        do {
            engine = try makeEngine(echo: false, gen: generation)
            watchConfiguration()
        } catch let error as NSError where error.domain != "Veu" {
            // macOS didn't hand the microphone over yet (e.g. right after echo cancellation was
            // freed): the watchdog tries again in a moment.
            Log.write("microphone didn't start yet: \(error.code)")
        }
    }

    /// Safety net: if the microphone gives no sound at all (macOS hasn't handed it over yet, or
    /// gives pure silence), start it again, as many times as needed, without losing what's recorded.
    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.active, !self.paused else { return }
            self.lock.lock(); let quiet = Date().timeIntervalSince(self.lastSound); self.lock.unlock()
            // (While echo cancellation is being set up nothing else gets sound: it takes over the moment it's ready.)
            guard quiet > (self.preparingEcho ? 6 : 1.2) else { return }
            self.lock.lock(); self.lastSound = Date(); self.lock.unlock()  // give the restart time
            self.restartMic()
        }
    }

    /// macOS stops the microphone when the sound devices change (AirPods connecting...): start it again at once.
    private func watchConfiguration() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = engine.map { engine in
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, self.active, self.engine === engine, !self.preparingEcho, !engine.isRunning else { return }
                self.restartMic()
            }
        }
    }

    private func restartMic() {
        let wasEcho = echoEngine != nil
        generation += 1
        for e in [engine, echoEngine].compactMap({ $0 }) {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        engine = nil
        Self.free(echoEngine)
        echoEngine = nil
        useEcho = false
        do {
            engine = try makeEngine(echo: false, gen: generation)
            watchConfiguration()
            Log.write("microphone stopped; restarted it (was echo: \(wasEcho))")
        } catch {
            Log.write("microphone restart failed: \(error.localizedDescription)")
        }
    }

    /// Sets up echo cancellation in the background (doesn't turn the mic on). Call when idle.
    func prepareEchoCancellation() {
        guard spareEcho == nil, !preparingEcho else { return }
        preparingEcho = true
        Self.echoQueue.async {
            let started = Date()
            let engine = try? Self.echoEngine()
            Log.write("echo cancellation prepared ok=\(engine != nil) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            DispatchQueue.main.async {
                self.preparingEcho = false
                guard let engine else { return }
                guard self.active, !self.useEcho else { return self.keepSpare(engine) }
                // You started talking meanwhile, and the normal microphone has gone silent because of this one: go on with it.
                self.generation += 1
                if let old = self.engine {
                    old.inputNode.removeTap(onBus: 0)
                    old.stop()
                }
                self.engine = nil
                self.useEcho = true
                self.lock.lock(); self.lastSound = Date(); self.lock.unlock()  // the silence until now wasn't its fault
                do { self.echoEngine = try self.makeEngine(echo: true, gen: self.generation, reuse: engine) } catch {
                    self.useEcho = false
                    Self.free(engine)
                    self.restartMic()
                }
            }
        }
    }

    /// Frees the prepared echo cancellation (when you switch "Keep playing" off).
    func dropEchoCancellation() {
        if let spareObserver { NotificationCenter.default.removeObserver(spareObserver) }
        spareObserver = nil
        Self.free(spareEcho)
        spareEcho = nil
    }

    /// Lets go of an echo-cancelling engine on its queue, never while another one is being set up.
    private static func free(_ engine: AVAudioEngine?) {
        guard let engine else { return }
        echoQueue.async { withExtendedLifetime(engine) {} }
    }

    private func takeSpare() -> AVAudioEngine? {
        let spare = spareEcho
        dropEchoCancellation()
        return spare
    }

    private func keepSpare(_ engine: AVAudioEngine) {
        dropEchoCancellation()
        spareEcho = engine
        let devices = SpeakerMute.devices()
        // Mic or speakers changed (AirPods...): it's set up again for the new ones the next
        // time nothing is playing.
        spareObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: .main) { [weak self] _ in
            // (Setting it up sends this too, with the same devices as before.)
            if SpeakerMute.devices() != devices { self?.dropEchoCancellation() }
        }
    }

    /// Test (`--echo-race`): six set-ups asked for at the same time. `done` on the main thread.
    static func race(queued: Bool, done: @escaping (String) -> Void) {
        let group = DispatchGroup(), started = Date()
        for _ in 0..<6 {
            (queued ? echoQueue : DispatchQueue.global(qos: .userInitiated)).async(group: group) {
                guard let engine = try? echoEngine() else { return }
                withExtendedLifetime(engine) { _ = engine.inputNode.outputFormat(forBus: 0) }
            }
        }
        group.notify(queue: .main) { done("finished in \(Int(Date().timeIntervalSince(started) * 1000)) ms\n") }
    }

    private static func echoEngine() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        try engine.inputNode.setVoiceProcessingEnabled(true)
        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        return engine
    }

    private func makeEngine(echo: Bool, gen: Int, reuse: AVAudioEngine? = nil) throws -> AVAudioEngine {
        let engine = echo ? try (reuse ?? Self.echoEngine()) : AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Veu", code: 1, userInfo: [NSLocalizedDescriptionKey: L("No microphone input")])
        }
        // With echo cancellation the cleaned voice is the first channel; the others are raw mics.
        var mono: AVAudioFormat?
        if echo, inputFormat.channelCount > 1 {
            mono = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1)
        }
        let converter = AVAudioConverter(from: mono ?? inputFormat, to: Self.targetFormat)
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self, gen == self.generation, echo == self.useEcho else { return }
            self.append(buffer, mono: mono, converter: converter)
        }
        engine.prepare()
        try engine.start()
        return engine
    }

    /// The last `seconds` of audio so far, without stopping (for the live preview).
    func snapshot(lastSeconds seconds: Double) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let count = min(samples.count, Int(seconds * 16_000))
        return Array(samples.suffix(count))
    }

    /// Stops and returns everything recorded.
    func stop() -> [Float] {
        stopEngines()
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples.removeAll()
        return out
    }

    private func stopEngines() {
        active = false
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        watchdog?.invalidate()
        watchdog = nil
        generation += 1
        for e in [engine, echoEngine].compactMap({ $0 }) {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        if let echoEngine { keepSpare(echoEngine) }  // ready for next time
        engine = nil
        echoEngine = nil
        useEcho = false
    }

    private func append(_ buffer: AVAudioPCMBuffer, mono: AVAudioFormat?, converter: AVAudioConverter?) {
        if paused {
            level = 0
            return
        }
        var buffer = buffer
        if let mono, let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
           let from = buffer.floatChannelData?[0], let to = one.floatChannelData?[0] {
            to.update(from: from, count: Int(buffer.frameLength))
            one.frameLength = buffer.frameLength
            buffer = one
        }
        guard let converted = Self.convert(buffer, with: converter) else { return }
        // Loudness for the meter (RMS, scaled so normal speech fills it).
        var sum: Float = 0
        for s in converted { sum += s * s }
        let rms = converted.isEmpty ? 0 : (sum / Float(converted.count)).squareRoot()
        level = min(1, rms * 12)
        let real = converted.contains { $0 != 0 }
        lock.lock()
        samples.append(contentsOf: converted)
        if real { lastSound = Date() }
        let waited = real ? waitingSince.map { Date().timeIntervalSince($0) } : nil
        if real { waitingSince = nil }
        lock.unlock()
        if let waited { Log.write("microphone: first sound after \(Int(waited * 1000)) ms\(mono != nil ? " (echo cancellation)" : "")") }
    }

    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter?,
                        final: Bool = false) -> [Float]? {
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = final ? .endOfStream : .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if error != nil { return nil }
        guard let data = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }

    /// Reads an audio file (any format macOS knows) as 16 kHz mono samples.
    /// In blocks and until nothing comes: `file.length` is only a guess for some formats (the phone's .aac), and the end would be missing.
    static func readFile(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 262_144) else { return [] }
        var all: [Float] = []
        while true {
            do { try file.read(into: buffer, frameCount: buffer.frameCapacity) } catch {
                if all.isEmpty { throw error }
                break  // the end, or a damaged part: keep what there is
            }
            guard buffer.frameLength > 0 else { break }
            all += convert(buffer, with: converter) ?? []
        }
        return all
    }

    /// Overall loudness of a recording, to skip silent ones (whisper invents text from silence).
    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }
}
