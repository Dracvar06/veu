import Foundation

/// Fast cleanup with no AI: removes "um/eh", fixes spaces and the first capital.
enum TextCleaner {
    static let fillers = ["um", "umm", "uh", "uhh", "uhhh", "uhm", "erm", "hmm", "hm", "mm", "mmm", "mh",
                          "ehh", "ehm", "emm", "eeh", "mmh"]

    /// Phrases whisper is known to invent from silence or noise.
    static let hallucinations = [
        "subtítols realitzats per la comunitat d'amara.org",
        "subtítulos realizados por la comunidad de amara.org",
        "thank you for watching", "thanks for watching",
        "gràcies per veure el vídeo", "gracias por ver el video",
        "subtítols", "subtítulos", "[música]", "(música)", "[music]", "[blank_audio]",
    ]

    static func clean(_ raw: String, removeFillers: Bool = true, capitalize: Bool = true) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        if hallucinations.contains(where: { lower == $0.trimmingCharacters(in: CharacterSet(charactersIn: " .!")) }) {
            return ""
        }
        // Drop bracketed noise tags like [Music] or (laughs).
        text = text.replacingOccurrences(of: #"\s*[\[\(][^\]\)]{1,30}[\]\)]\s*"#, with: " ", options: .regularExpression)

        // Filler words, with the comma that often follows them.
        if removeFillers {
            let pattern = #"(?i)(?<![\p{L}'’])(?:"# + fillers.joined(separator: "|") + #")(?![\p{L}'’])[,.]?"#
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            text = removeRepeats(text)
        }

        // Tidy spaces and punctuation left behind.
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"([,;:])\s*([,.;:!?])"#, with: "$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[\s,.;:]+"#, with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Capital letter at the start, and after ". " where a filler was removed.
        if capitalize, let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        return capitalizeAfterSentenceEnds(text)
    }

    /// Repeats that are correct on purpose ("I know that that is true", "she had had enough").
    static let allowedRepeats: Set<String> = ["that", "had", "is", "ha", "bye", "no", "sí", "si", "very", "molt", "really"]

    /// Stutters and false starts: "que que" -> "que", "i després i després" -> "i després".
    static func removeRepeats(_ text: String) -> String {
        var out = text
        // Longest phrases first (3 words, then 2, then 1), only when repeated right away.
        for n in stride(from: 3, through: 1, by: -1) {
            let word = #"[\p{L}\p{N}'’]+"#
            let phrase = Array(repeating: word, count: n).joined(separator: #"\s+"#)
            let pattern = #"(?i)(?<![\p{L}\p{N}'’])("# + phrase + #")(?:,?\s+\1)+(?![\p{L}\p{N}'’])"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = out as NSString
            var result = ""
            var last = 0
            for m in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                let first = ns.substring(with: m.range(at: 1))
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                if n == 1, allowedRepeats.contains(first.lowercased()) {
                    result += ns.substring(with: m.range)  // keep as said
                } else {
                    result += first
                }
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            out = result
        }
        // A whole short sentence said again and again ("Part 32. Part 32. Part 32."),
        // but never words across a full stop ("…the lab. The lab was…" stays).
        let sentence = #"(?<![\p{L}\p{N}'’])([\p{Lu}\p{N}][\p{L}\p{N}'’]*(?:\s+[\p{L}\p{N}'’]+){0,3})([.!?])(?:\s+\1\2)+(?=\s|$)"#
        out = out.replacingOccurrences(of: sentence, with: "$1$2", options: .regularExpression)
        return out
    }

    /// Chat style: drop a single full stop at the very end ("ok see you." -> "ok see you").
    static func dropFinalFullStop(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix("..") else { return text }
        return String(text.dropLast())
    }

    /// "fine. so" -> "fine. So", but leaves "claude.ai" and "3.5" alone (needs a space).
    private static func capitalizeAfterSentenceEnds(_ text: String) -> String {
        var out = ""
        var sawEnd = false
        var sawSpace = false
        for ch in text {
            if sawEnd && sawSpace && ch.isLetter {
                out += ch.uppercased()
                sawEnd = false
                sawSpace = false
                continue
            }
            if ".!?".contains(ch) {
                sawEnd = true
                sawSpace = false
            } else if ch.isWhitespace {
                if sawEnd { sawSpace = true }
            } else {
                sawEnd = false
                sawSpace = false
            }
            out.append(ch)
        }
        return out
    }
}
