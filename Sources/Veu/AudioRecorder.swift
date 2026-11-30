import AVFoundation
import Foundation

/// Records the microphone and converts it to what whisper wants: 16 kHz, mono, Float32.
/// The microphone is only open while recording (the orange dot shows only then).
final class AudioRecorder {
    static let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                            channels: 1, interleaved: false)!

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private let lock = NSLock()

    /// Latest loudness, 0...1, for the little level meter.
    private(set) var level: Float = 0

    var isRecording: Bool { engine != nil }
    /// While paused the microphone stays open but nothing is kept.
    var paused = false

    func start() throws {
        stopEngine()
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        level = 0
        paused = false

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Veu", code: 1, userInfo: [NSLocalizedDescriptionKey: L("No microphone input")])
        }
        let converter = AVAudioConverter(from: inputFormat, to: Self.targetFormat)
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// The last `seconds` of audio so far, without stopping (for the live preview).
    func snapshot(lastSeconds seconds: Double) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let count = min(samples.count, Int(seconds * 16_000))
        return Array(samples.suffix(count))
    }

    /// Stops and returns everything recorded.
    func stop() -> [Float] {
        stopEngine()
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples.removeAll()
        return out
    }

    private func stopEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        if paused {
            level = 0
            return
        }
        guard let converted = Self.convert(buffer, with: converter) else { return }
        // Loudness for the meter (RMS, scaled so normal speech fills it).
        var sum: Float = 0
        for s in converted { sum += s * s }
        let rms = converted.isEmpty ? 0 : (sum / Float(converted.count)).squareRoot()
        level = min(1, rms * 12)
        lock.lock(); samples.append(contentsOf: converted); lock.unlock()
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

    /// Reads an audio file (any format macOS knows) as 16 kHz mono samples. Used by the test mode.
    static func readFile(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            return []
        }
        try file.read(into: buffer)
        let converter = AVAudioConverter(from: format, to: targetFormat)
        return convert(buffer, with: converter, final: true) ?? []
    }

    /// Overall loudness of a recording, to skip silent ones (whisper invents text from silence).
    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }
}
