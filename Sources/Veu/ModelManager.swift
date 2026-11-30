import Foundation

/// Gets the speech model onto the Mac: reuses a copy another dictation app already has
/// (an instant clone on APFS, no extra disk space), or downloads it once.
final class ModelManager: NSObject, URLSessionDownloadDelegate {
    static let shared = ModelManager()

    private var session: URLSession?
    private var progress: ((Double) -> Void)?
    private var completion: ((Error?) -> Void)?

    var isReady: Bool { FileManager.default.fileExists(atPath: Settings.modelURL.path) }

    /// Tries to reuse an existing copy. Returns true if the model is now in place.
    @discardableResult
    func reuseExistingCopy() -> Bool {
        if isReady { return true }
        let fm = FileManager.default
        for source in Settings.existingModelCopies where fm.fileExists(atPath: source.path) {
            try? fm.createDirectory(at: Settings.modelURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.copyItem(at: source, to: Settings.modelURL)) != nil {
                Log.write("model reused from \(source.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)")
                return true
            }
        }
        return false
    }

    func download(progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        guard session == nil else { return }
        self.progress = progress
        self.completion = completion
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.session = session
        session.downloadTask(with: Settings.modelDownloadURL).resume()
        Log.write("model download started")
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        let total = expected > 0 ? expected : Settings.modelSizeBytes
        progress?(min(1, Double(written) / Double(total)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        do {
            let size = (try fm.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
            guard size > 1_000_000_000 else {
                throw NSError(domain: "Veu", code: 2, userInfo: [NSLocalizedDescriptionKey: L("The download was incomplete. Please try again.")])
            }
            try fm.createDirectory(at: Settings.modelURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: Settings.modelURL)
            try fm.moveItem(at: location, to: Settings.modelURL)
            finish(nil)
        } catch {
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(error) }
    }

    private func finish(_ error: Error?) {
        Log.write("model download finished, error=\(error?.localizedDescription ?? "none")")
        let done = completion
        completion = nil
        progress = nil
        session?.finishTasksAndInvalidate()
        session = nil
        done?(error)
    }
}
