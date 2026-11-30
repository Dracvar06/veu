import AppKit
import Foundation

/// Learns from your corrections. After a dictation lands in a text box, Veu watches that one
/// box for up to a minute. If you fix a name or term in what it typed ("Clàudia" -> "Claude"),
/// the notch asks whether to add it to your words. It never adds anything by itself, reads only
/// that box, never password fields, and keeps nothing unless you click Add.
final class CorrectionWatcher {
    var onSuggestion: ((_ word: String, _ heardAs: String) -> Void)?

    private var element: AXUIElement?
    private var pasted = ""
    private var prefix = ""
    private var suffix = ""
    private var lastSeen: String?
    private var timer: Timer?
    private var deadline = Date()

    /// Starts watching the box that has focus right after `text` was pasted.
    func watch(pasted text: String) {
        stop()
        guard Prefs.shared.learnCorrections else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.begin(text) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        element = nil
        lastSeen = nil
    }

    private func begin(_ text: String) {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty, let box = Paster.focusedTextElement(), let value = Paster.value(of: box),
              value.count < 50_000, let range = value.range(of: core, options: .backwards) else { return }
        element = box
        pasted = core
        prefix = String(value[..<range.lowerBound])
        suffix = String(value[range.upperBound...])
        lastSeen = value
        deadline = Date().addingTimeInterval(60)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.check() }
    }

    private func check() {
        guard Date() < deadline, let element, let value = Paster.value(of: element) else { return stop() }
        defer { lastSeen = value }
        guard value == lastSeen else { return }  // still typing: wait until it stays the same
        guard value.count >= prefix.count + suffix.count, value.hasPrefix(prefix), value.hasSuffix(suffix) else { return }
        let edited = String(value.dropFirst(prefix.count).dropLast(suffix.count))
        // The text is gone or mostly rewritten (you sent the message, or cleared the box): what's
        // there now is something new, not a fix of what Veu typed.
        if Self.isGone(typed: pasted, now: edited) { return stop() }
        guard edited != pasted, let (word, heardAs) = Self.suggestion(typed: pasted, corrected: edited) else { return }
        stop()
        onSuggestion?(word, heardAs)
    }

    // MARK: Finding the fix (also used by the `--correction` test)

    /// The first replacement that looks like a name or term being fixed, or nil.
    static func suggestion(typed: String, corrected: String) -> (word: String, heardAs: String)? {
        let a = words(typed), b = words(corrected)
        for (old, new) in replacements(a, b) {
            let oldText = old.joined(separator: " "), newText = new.joined(separator: " ")
            guard old.count <= 3, new.count <= 3, oldText != newText, looksLikeTermFix(old: oldText, new: newText) else { continue }
            if Prefs.shared.words.contains(where: { $0.word == newText && $0.variants.contains { $0.lowercased() == oldText.lowercased() } }) {
                continue
            }
            return (newText, oldText)
        }
        return nil
    }

    /// True when fewer than half of the typed words are still there, in order.
    static func isGone(typed: String, now: String) -> Bool {
        let a = words(typed), b = words(now)
        guard !a.isEmpty else { return true }
        return Double(commonCount(a, b)) < Double(a.count) * 0.5
    }

    private static func commonCount(_ a: [String], _ b: [String]) -> Int {
        var row = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var diagonal = 0
            for j in 0..<b.count {
                let above = row[j + 1]
                row[j + 1] = x == b[j] ? diagonal + 1 : max(row[j + 1], row[j])
                diagonal = above
            }
        }
        return row[b.count]
    }

    /// Words without the punctuation around them ("Claude," -> "Claude").
    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-'’")))
        }.filter { !$0.isEmpty }
    }

    /// Pieces of `a` that were replaced by pieces of `b`, with unchanged words on both sides
    /// (so text you add at the end, or words you only delete, don't count).
    private static func replacements(_ a: [String], _ b: [String]) -> [([String], [String])] {
        // Longest common subsequence of words.
        var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [([String], [String])] = []
        var i = 0, j = 0
        var old: [String] = [], new: [String] = []
        var sawMatchBefore = false
        func flush(matchedAfter: Bool) {
            if !old.isEmpty, !new.isEmpty, sawMatchBefore || matchedAfter { out.append((old, new)) }
            old = []; new = []
        }
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                flush(matchedAfter: true)
                sawMatchBefore = true
                i += 1; j += 1
            } else if j < b.count, i == a.count || lcs[i][j + 1] >= lcs[i + 1][j] {
                new.append(b[j]); j += 1
            } else {
                old.append(a[i]); i += 1
            }
        }
        if !old.isEmpty, !new.isEmpty, sawMatchBefore { out.append((old, new)) }  // the last words were replaced
        return out
    }

    /// A name, acronym or term (capital letter or digit, and spelled a bit alike), or the same
    /// letters joined or split ("eigen value" -> "eigenvalue"). Grammar fixes ("vaig" -> "he")
    /// are left out: in the word list they would change that word everywhere.
    static func looksLikeTermFix(old: String, new: String) -> Bool {
        let squash = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        if squash(old) == squash(new), old.lowercased() != new.lowercased() { return true }  // joined/split
        let hasCapital = new.contains { $0.isUppercase || $0.isNumber }
        guard hasCapital else { return false }
        if old == new.lowercased() || old.lowercased() == new.lowercased() { return true }  // "ucsb" -> "UCSB"
        let letters = new.filter(\.isLetter)
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return true }        // acronym: "you see SB" -> "UCSB"
        let x = Array(old.lowercased().folding(options: .diacriticInsensitive, locale: nil))
        let y = Array(new.lowercased().folding(options: .diacriticInsensitive, locale: nil))
        return Double(distance(x, y)) / Double(max(x.count, y.count, 1)) <= 0.5
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = a[i - 1] == b[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
                previous = current
            }
        }
        return row[b.count]
    }
}
