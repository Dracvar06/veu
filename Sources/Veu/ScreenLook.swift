import AppKit
import ScreenCaptureKit

/// One picture of the screen you're working on, taken only when Ask Veu's model says it needs to see
/// it for your question. Kept in memory only, never saved.
enum ScreenLook {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    /// macOS asks once; after that it only works from System Settings.
    static func requestAccess() { CGRequestScreenCaptureAccess() }
    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }

    /// A JPEG, or nil. Tests replace this with a file.
    static var picture: () async -> Data? = capture

    private static func capture() async -> Data? {
        guard allowed, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let pointer = CGEvent(source: nil)?.location ?? .zero  // same coordinates as the displays' frames
        guard let display = content.displays.first(where: { $0.frame.contains(pointer) }) ?? content.displays.first else { return nil }
        let me = content.applications.filter { $0.processID == getpid() }  // not Veu's own notch
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = min(1, 1800 / CGFloat(max(display.width, 1)))  // readable, and quick to send
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.showsCursor = true  // "what's this?" often means what you point at
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }
}
