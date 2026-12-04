import AVFoundation
import Foundation
import Network

/// Receives recordings from the Veu app on your phone (the `android` folder). Optional, off by default (Settings › Lectures).
/// Only devices on your own Tailscale network are answered (it encrypts the way there), and only with the code from Settings.
/// `PUT /recording?started=<ms>` with the audio as the body. `GET /hello` checks the address and the code.
final class PhoneInbox {
    static let shared = PhoneInbox()
    static let port: UInt16 = 7464
    private static let limit = 600_000_000  // bytes: about 12 hours

    /// A recording has arrived complete. Main thread.
    var onRecording: (URL, Date) -> Void = { _, _ in }
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "veu.phone")

    static func newCode() -> String {
        let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")  // nothing that looks like something else
        return (0..<4).map { _ in String((0..<4).map { _ in letters.randomElement()! }) }.joined(separator: "-")
    }

    /// This Mac's address on Tailscale, to type into the phone.
    static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let a = p?.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip >> 22 == 0x6440_0000 >> 22 { return "\(ip >> 24).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)" }
        }
        return nil
    }

    func set(_ on: Bool) {
        if !on { listener?.cancel(); listener = nil; return }
        guard listener == nil, let port = NWEndpoint.Port(rawValue: Self.port),
              let new = try? NWListener(using: .tcp, on: port) else { return }
        new.newConnectionHandler = { [weak self] in self?.serve($0) }
        new.stateUpdateHandler = { state in
            if case .failed(let error) = state { Log.write("phone: can't listen: \(error)") }
        }
        new.start(queue: queue)
        listener = new
        Log.write("phone: ready for recordings")
    }

    /// 100.64.0.0/10 and fd7a:115c:a1e0::/48 are Tailscale's.
    private static func allowed(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        func four(_ b: ArraySlice<UInt8>) -> Bool {
            let b = Array(b)
            return (b[0] == 100 && b[1] & 0xC0 == 64) || b[0] == 127
        }
        switch host {
        case .ipv4(let a): return four([UInt8](a.rawValue)[...])
        case .ipv6(let a):
            let b = [UInt8](a.rawValue)
            if a == .loopback { return true }
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return four(b[12...]) }
            return Array(b[0..<6]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
        default: return false
        }
    }

    private static func plain(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        let b: [UInt8]
        switch host {
        case .ipv4(let a): b = [UInt8](a.rawValue)
        case .ipv6(let a): b = [UInt8](a.rawValue.suffix(4))
        default: return nil
        }
        return b.count == 4 && b[0] == 100 && b[1] & 0xC0 == 64 ? b.map(String.init).joined(separator: ".") : nil
    }

    private func serve(_ c: NWConnection) {
        guard Self.allowed(c.endpoint) else { return c.cancel() }
        c.start(queue: queue)
        readHead(c, Data())
    }

    private func readHead(_ c: NWConnection, _ soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, ended, error in
            guard let self, let data, error == nil else { return c.cancel() }
            let all = soFar + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                return ended || all.count > 16_384 ? c.cancel() : self.readHead(c, all)
            }
            self.handle(c, head: String(decoding: all[..<end.lowerBound], as: UTF8.self), body: Data(all[end.upperBound...]))
        }
    }

    private func answer(_ c: NWConnection, _ code: Int, _ text: String) {
        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "No")\r\nContent-Type: text/plain\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data((head + text).utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            self.queue.asyncAfter(deadline: .now() + 1) { c.cancel() }
        })
    }

    private func handle(_ c: NWConnection, head: String, body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        func header(_ name: String) -> String? {
            lines.dropFirst().first { $0.lowercased().hasPrefix(name + ":") }?.split(separator: ":", maxSplits: 1).last?
                .trimmingCharacters(in: .whitespaces)
        }
        let request = lines[0].split(separator: " ")
        let code = DispatchQueue.main.sync { Prefs.shared.phoneCode }
        guard !code.isEmpty, let given = header("authorization"), Self.same(given, "Bearer " + code) else { return answer(c, 403, "wrong code") }
        guard request.count >= 2, let url = URLComponents(string: String(request[1])) else { return answer(c, 400, "?") }
        // The phone says whether it rings alarms for this Mac. Then this is where to send them.
        if let alarms = header("x-veu-alarms"), let address = Self.plain(c.endpoint) {
            UserDefaults.standard.set(alarms == "1" ? address : nil, forKey: PhoneAlarms.addressKey)
        }
        if request[0] == "GET", url.path == "/hello" { return answer(c, 200, "Veu") }
        guard request[0] == "PUT", url.path == "/recording",
              let ms = url.queryItems?.first(where: { $0.name == "started" })?.value.flatMap(Double.init), ms > 1_600_000_000_000,
              ms < (Date().timeIntervalSince1970 + 86_400) * 1000,
              let size = header("content-length").flatMap(Int.init), size > 1000, size < Self.limit else { return answer(c, 400, "not a recording") }
        let id = String(Int(ms))
        // It came before and only the answer got lost: don't keep it twice.
        if Self.received.contains(id) { return answer(c, 200, "already here") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("veu-phone-\(UUID().uuidString).aac")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file) else { return answer(c, 500, "can't save") }
        func fail(_ why: String) {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
            Log.write("phone: recording not received (\(why))")
            c.cancel()
        }
        var got = 0
        func take(_ data: Data) -> Bool {
            got += data.count
            return got <= size && (try? handle.write(contentsOf: data)) != nil
        }
        func finish() {
            try? handle.close()
            DispatchQueue.main.async {
                guard let place = LectureSession.adopt(phoneAudio: file, started: Date(timeIntervalSince1970: ms / 1000)) else {
                    try? FileManager.default.removeItem(at: file)
                    return self.queue.async { self.answer(c, 500, "can't save") }
                }
                Self.received = Array((Self.received + [id]).suffix(500))
                Log.write("phone: recording received, \(size / 1000) KB")
                self.queue.async { self.answer(c, 200, "saved") }
                self.onRecording(place, Date(timeIntervalSince1970: ms / 1000))
            }
        }
        func more() {
            guard got < size else { return finish() }
            c.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, ended, error in
                if let data, !data.isEmpty, !take(data) { return fail("disk") }
                if got < size, ended || error != nil { return fail("connection lost") }
                more()
            }
        }
        guard take(body) else { return fail("disk") }
        more()
    }

    /// Takes the same time whatever was wrong.
    private static func same(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static var received: [String] {
        get { UserDefaults.standard.stringArray(forKey: "phoneReceived") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "phoneReceived") }
    }
}
