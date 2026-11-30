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

        // Tidy spaces and punctuation left behind (line breaks stay).
        text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+([,.;:!?])"#, with: "$1", options: .regularExpression)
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

    // MARK: Line breaks

    /// Spoken layout words. `paragraph` = blank line; `stop` = also ends the sentence.
    static let breakWords: [(phrase: String, paragraph: Bool, stop: Bool)] = [
        ("punt i a part", true, true), ("punto y aparte", true, true), ("punto y a parte", true, true),
        ("nou paràgraf", true, false), ("nuevo párrafo", true, false), ("new paragraph", true, false),
        ("next paragraph", true, false),
        ("nova línia", false, false), ("nova linia", false, false), ("línia nova", false, false),
        ("nueva línea", false, false), ("new line", false, false), ("next line", false, false),
    ]
    /// "a new line of shoes", "una nova línia de tren": the words used as words, not commands.
    private static let breakWordsBefore: Set<String> = ["a", "an", "the", "this", "that", "our", "una", "la", "aquesta",
                                                         "aquella", "nostra", "esta", "nuestra", "otra", "altra"]
    private static let breakWordsAfter: Set<String> = ["of", "for", "de", "d", "del", "per", "para", "in", "a"]

    /// "Estimada Esther, nova línia, t'escric…" -> "Estimada Esther,\nT'escric…"
    static func applyBreakWords(_ text: String) -> String {
        var out = text
        for entry in breakWords {
            let words = entry.phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = #"(?i)([,;:.!?…]?)[ \t]*(?<![\p{L}'’])"# + words.joined(separator: #"\s+"#)
                + #"(?![\p{L}'’])[,;:.!]?[ \t]*"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = out as NSString
            var result = ""
            var last = 0
            for m in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                let before = ns.substring(to: m.range.location)
                let after = ns.substring(from: m.range.location + m.range.length)
                let prevWord = before.split(whereSeparator: { !$0.isLetter }).last.map { $0.lowercased() } ?? ""
                let nextWord = after.split(whereSeparator: { !$0.isLetter }).first.map { $0.lowercased() } ?? ""
                let used = ns.substring(with: m.range(at: 1))
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                last = m.range.location + m.range.length
                if breakWordsBefore.contains(prevWord) || (!after.isEmpty && breakWordsAfter.contains(nextWord)) {
                    result += ns.substring(with: m.range)  // just words in a sentence
                    continue
                }
                // Keep what ended the line before: "?" stays "?", a comma stays (greetings), a
                // full stop is added only for "punt i a part".
                var end = used
                if entry.stop, end.isEmpty || end == "," || end == ";" || end == ":" { end = "." }
                if before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { end = "" }
                result += end + (entry.paragraph ? "\n\n" : "\n")
            }
            result += ns.substring(from: last)
            out = result
        }
        return tidyLines(out)
    }

    /// Emails: the greeting and the sign-off on their own lines.
    static let greetings = ["estimada", "estimat", "estimades", "estimats", "benvolguda", "benvolgut", "benvolgudes",
                            "benvolguts", "hola", "bon dia", "bona tarda", "bon vespre", "dear", "hi", "hello", "hey",
                            "good morning", "good afternoon", "querida", "querido", "queridas", "queridos",
                            "estimado", "estimados", "apreciada", "apreciado", "buenos días", "buenas tardes"]
    static let signOffs = ["salutacions", "una salutació", "cordialment", "atentament", "una abraçada", "petons",
                           "moltes gràcies", "gràcies", "fins aviat", "best regards", "kind regards", "warm regards",
                           "best wishes", "all the best", "regards", "best", "cheers", "sincerely", "many thanks",
                           "thanks", "thank you", "saludos", "un saludo", "atentamente", "un abrazo", "muchas gracias",
                           "gracias", "hasta pronto"]

    static func letterLayout(_ text: String) -> String {
        var out = text
        // "Estimada Esther Prat, t'envio…" -> "Estimada Esther Prat,\n\nT'envio…"
        let hello = #"(?i)^((?:"# + greetings.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            + #")(?![\p{L}'’])[^,.!?\n]{0,40}[,!])[ \t]+(?=\S)"#
        out = out.replacingOccurrences(of: hello, with: "$1\n\n", options: .regularExpression)
        // "…per Nadal. Salutacions, Eloi." -> "…per Nadal.\n\nSalutacions,\nEloi"
        let bye = #"(?i)([.!?])[ \t]+((?:"# + signOffs.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            + #")(?![\p{L}'’]))[,.!]?(?:[ \t]*,?[ \t]*((?-i:\p{Lu})[\p{L}'’-]+(?:[ \t]+(?-i:\p{Lu})[\p{L}'’-]+){0,2}))?[.!]?[ \t]*$"#
        if let regex = try? NSRegularExpression(pattern: bye),
           let m = regex.firstMatch(in: out, range: NSRange(location: 0, length: (out as NSString).length)) {
            let ns = out as NSString
            let closing = ns.substring(with: m.range(at: 2))
            let name = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
            out = ns.substring(to: m.range.location) + ns.substring(with: m.range(at: 1)) + "\n\n" + closing
                + (name.isEmpty ? "," : ",\n" + name)
        }
        return tidyLines(out)
    }

    /// No spaces around line breaks, at most one blank line, a capital at the start of each line.
    static func tidyLines(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var lineStart = true
        for ch in out {
            if lineStart, ch.isLetter {
                result += ch.uppercased()
                lineStart = false
                continue
            }
            if ch == "\n" { lineStart = true } else if !ch.isWhitespace && !"¿¡\"'«“‘(".contains(ch) { lineStart = false }
            result.append(ch)
        }
        return result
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
