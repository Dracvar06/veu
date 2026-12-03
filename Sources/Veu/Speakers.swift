import CoreML
import CryptoKit
import FluidAudio
import Foundation

/// Who speaks when in a lecture or a meeting ("Speaker 1", "Speaker 2"...), worked out on this Mac after it ends.
/// It tells voices apart, it doesn't know whose they are, and nothing about a voice is kept.
/// Optional (Settings › Lectures). The models (about 22 MB) are downloaded once, when you turn it on.
enum Speakers {
    struct Turn { let speaker: String; let start: Double; let end: Double }

    private static var folder: URL { Settings.supportDir.appendingPathComponent("voices") }

    /// Downloads the models if they aren't here yet. `done` on the main thread.
    static func prepare(done: @escaping (Bool) -> Void) {
        Task.detached(priority: .utility) {
            let ok = await download()
            await MainActor.run { done(ok) }
        }
    }

    static var isReady: Bool { files.keys.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } }

    /// One exact version, and each file only counts if its fingerprint is the expected one.
    private static let base = "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/7eab74f3463c736418d0eb10296261ae581146c9/"
    private static let files = [
        "plda-parameters.json": "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f",
        "Embedding.mlmodelc/coremldata.bin": "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004",
        "Embedding.mlmodelc/metadata.json": "1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5",
        "Embedding.mlmodelc/model.mil": "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3",
        "Embedding.mlmodelc/analytics/coremldata.bin": "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682",
        "Embedding.mlmodelc/weights/weight.bin": "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b",
        "FBank.mlmodelc/coremldata.bin": "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759",
        "FBank.mlmodelc/metadata.json": "2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a",
        "FBank.mlmodelc/model.mil": "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed",
        "FBank.mlmodelc/analytics/coremldata.bin": "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a",
        "FBank.mlmodelc/weights/weight.bin": "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36",
        "PldaRho.mlmodelc/coremldata.bin": "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418",
        "PldaRho.mlmodelc/metadata.json": "b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945",
        "PldaRho.mlmodelc/model.mil": "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041",
        "PldaRho.mlmodelc/analytics/coremldata.bin": "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7",
        "PldaRho.mlmodelc/weights/weight.bin": "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36",
        "Segmentation.mlmodelc/coremldata.bin": "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc",
        "Segmentation.mlmodelc/metadata.json": "88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124",
        "Segmentation.mlmodelc/model.mil": "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f",
        "Segmentation.mlmodelc/analytics/coremldata.bin": "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb",
        "Segmentation.mlmodelc/weights/weight.bin": "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2",
    ]

    private static func download() async -> Bool {
        for (name, fingerprint) in files {
            let place = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: place.path) { continue }
            do {
                guard let url = URL(string: base + name) else { return false }
                let (data, response) = try await URLSession.shared.data(from: url)
                let found = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard (response as? HTTPURLResponse)?.statusCode == 200, found == fingerprint else {
                    Log.write("speakers: \(name) isn't the expected file")
                    return false
                }
                try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: place, options: .atomic)
            } catch {
                Log.write("speakers: couldn't download \(name): \(error.localizedDescription)")
                return false
            }
        }
        Log.write("speakers: models ready")
        return true
    }

    private static func models() async throws -> OfflineDiarizerModels {
        guard await download() else { throw CocoaError(.fileReadNoSuchFile) }
        func load(_ name: String, _ units: MLComputeUnits) async throws -> MLModel {
            let config = MLModelConfiguration()
            config.computeUnits = units
            return try await MLModel.load(contentsOf: folder.appendingPathComponent(name + ".mlmodelc"), configuration: config)
        }
        // The last piece is a short list of numbers inside a JSON file.
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("plda-parameters.json"))) as? [String: Any]
        guard let psi = (json?["tensors"] as? [String: Any])?["psi"] as? [String: Any],
              let data = (psi["data_base64"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw CocoaError(.fileReadCorruptFile) }
        var numbers = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = numbers.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return OfflineDiarizerModels(segmentationModel: try await load("Segmentation", .all), fbankModel: try await load("FBank", .cpuOnly),
                                     embeddingModel: try await load("Embedding", .all), pldaRhoModel: try await load("PldaRho", .all),
                                     pldaPsi: numbers.map(Double.init), compilationDuration: 0)
    }

    /// The same segments with a speaker on each, split where the speaker changes. If it can't be done, they come back as they were.
    static func label(_ segments: [Whisper.Segment], audio: URL, done: @escaping ([Whisper.Segment]) -> Void) {
        Task.detached(priority: .utility) {
            let began = Date()
            var labelled = segments
            do {
                var config = OfflineDiarizerConfig()
                config.segmentation.stepRatio = 0.1  // these two catch short questions, not only long turns
                config.embedding.minSegmentDurationSeconds = 0
                config.segmentation.batchSize = 8    // less memory
                config.postProcessing.exclusiveSegments = true
                let manager = OfflineDiarizerManager(config: config)
                manager.initialize(models: try await models())
                let turns = try await manager.process(audio).segments.map {
                    Turn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
                }
                labelled = assign(turns, to: segments)
                Log.write("speakers: \(Set(labelled.compactMap(\.speaker)).count) in \(Int(Date().timeIntervalSince(began))) s")
            } catch {
                Log.write("speakers: \(error.localizedDescription)")
            }
            let result = labelled
            await MainActor.run { done(result) }
        }
    }

    /// Gives each sentence the voice heard most during it. Numbers go by who speaks first.
    static func assign(_ turns: [Turn], to segments: [Whisper.Segment]) -> [Whisper.Segment] {
        guard Set(turns.map(\.speaker)).count > 1 else { return segments }  // one voice: no labels needed
        let turns = turns.sorted { $0.start < $1.start }
        var numbers: [String: Int] = [:], last: Int?, out: [Whisper.Segment] = []
        for s in segments.flatMap(sentences) {
            var heard: [String: Double] = [:]
            for t in turns where t.start < s.end && t.end > s.start {
                heard[t.speaker, default: 0] += min(t.end, s.end) - max(t.start, s.start)
            }
            if let who = heard.max(by: { $0.value < $1.value })?.key {
                if numbers[who] == nil { numbers[who] = numbers.count + 1 }
                last = numbers[who]
            }
            // Same voice as the sentence before: they stay together.
            if let previous = out.last, previous.speaker == last, s.start - previous.end < 0.01, !previous.text.isEmpty, previous.end < s.end,
               previous.text.count < 400 {
                out[out.count - 1] = Whisper.Segment(start: previous.start, end: s.end, text: previous.text + " " + s.text, speaker: last)
            } else {
                out.append(Whisper.Segment(start: s.start, end: s.end, text: s.text, speaker: last))
            }
        }
        return out
    }

    /// One segment can hold a question and its answer: split into sentences, with times in proportion to their length.
    static func sentences(_ s: Whisper.Segment) -> [Whisper.Segment] {
        var parts: [String] = [], current = ""
        let words = s.text.split(separator: " ")
        for w in words {
            current += (current.isEmpty ? "" : " ") + w
            if let c = w.last, ".?!".contains(c), current.count > 1 { parts.append(current); current = "" }
        }
        if !current.isEmpty { parts.append(current) }
        guard parts.count > 1 else { return [s] }
        let total = Double(parts.reduce(0) { $0 + $1.count })
        var at = s.start
        return parts.map { p in
            let end = at + (s.end - s.start) * Double(p.count) / total
            defer { at = end }
            return Whisper.Segment(start: at, end: end, text: p)
        }
    }
}
