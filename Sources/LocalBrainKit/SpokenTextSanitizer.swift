//
//  SpokenTextSanitizer.swift
//  LocalBrainKit
//
//  Cleans and chunks LLM output before sending it to on-device neural TTS
//  (Piper / sherpa-onnx VITS + espeak-ng).
//
//  Why this exists: Piper VITS has a narrow phoneme vocabulary (English IPA +
//  basic ASCII punctuation). Feeding it inline <think> tags, markdown tokens
//  (`**`, `` ``` ``, `---`), URLs, emojis, non-ASCII symbols, punctuation-only
//  fragments, or huge unsplit paragraphs can cause the stochastic duration
//  predictor to emit vocalized gibberish noise instead of words.
//

import Foundation

public enum SpokenTextSanitizer {
    /// Maximum characters per synthesis chunk so Piper VITS never hits
    /// long-sequence attention drift or second-half duration collapse.
    public static let defaultMaxChunkCharacters = 150

    private static let emailAddressRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b"#,
        options: []
    )
    private static let standaloneDomainRegex = try! NSRegularExpression(
        pattern: #"(?i)\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.(?:com|org|net|io|dev|edu|gov|ai|app|co)\b"#,
        options: []
    )

    private static let completeThinkingRegex = try! NSRegularExpression(
        pattern: #"(?is)<(?:think|thought)\b[^>]*>.*?</(?:think|thought)>"#,
        options: []
    )
    private static let strayClosingThinkingRegex = try! NSRegularExpression(
        pattern: #"(?is)</(?:think|thought)>"#,
        options: []
    )
    private static let unclosedThinkingRegex = try! NSRegularExpression(
        pattern: #"(?is)<(?:think|thought)(?:\b[^>]*)?.*$"#,
        options: []
    )
    private static let controlTagRegex = try! NSRegularExpression(
        pattern: #"(?i)\[(?:POINT|SHAPE|HIGHLIGHT|MOTION):[^\[\]]*\]|\[e\d{1,3}\]"#,
        options: []
    )

    /// Strips `<think>` / `<thought>` reasoning blocks safely for both completed
    /// and incremental streaming text:
    /// - removes all complete `<think>...</think>` / `<thought>...</thought>` blocks,
    /// - drops everything up through any stray unmatched closing `</think>` / `</thought>`,
    /// - holds back (strips to end) any unclosed opening `<think` / `<thought` tag,
    /// - trims leading whitespace left behind after a removed leading thinking block
    ///   while keeping internal and trailing spacing intact for streaming monotonicity.
    public static func stripThinkingBlocks(_ raw: String) -> String {
        guard raw.contains("<") else { return raw }

        var removedLeadingBlock = false
        var output = ""
        let completeMatches = completeThinkingRegex.matches(
            in: raw,
            range: NSRange(raw.startIndex..., in: raw)
        )
        if completeMatches.isEmpty {
            output = raw
        } else {
            var cursor = raw.startIndex
            for match in completeMatches {
                guard let range = Range(match.range, in: raw) else { continue }
                output += raw[cursor..<range.lowerBound]
                cursor = range.upperBound
                if output.allSatisfy(\.isWhitespace) {
                    output.removeAll(keepingCapacity: true)
                    removedLeadingBlock = true
                    while cursor < raw.endIndex, raw[cursor].isWhitespace {
                        cursor = raw.index(after: cursor)
                    }
                } else if output.last?.isWhitespace == true {
                    while cursor < raw.endIndex, raw[cursor].isWhitespace {
                        cursor = raw.index(after: cursor)
                    }
                }
            }
            output += raw[cursor...]
        }

        let strayMatches = strayClosingThinkingRegex.matches(
            in: output,
            range: NSRange(output.startIndex..., in: output)
        )
        if let lastStray = strayMatches.last,
           let range = Range(lastStray.range, in: output) {
            output = String(output[range.upperBound...])
            removedLeadingBlock = true
        }

        // Check unclosed opening tag only when preceded by word boundary or end-of-string
        // (avoids falsely matching words like `<thinking>`).
        if let unclosedMatch = unclosedThinkingRegex.firstMatch(
            in: output,
            range: NSRange(output.startIndex..., in: output)
        ),
           let range = Range(unclosedMatch.range, in: output) {
            let afterOpenTag = String(output[range.lowerBound...])
            let isTagBoundary = afterOpenTag.range(
                of: #"(?is)^<(?:think|thought)(?:\b|$)"#,
                options: .regularExpression
            ) != nil
            if isTagBoundary {
                let prefix = String(output[..<range.lowerBound])
                if prefix.allSatisfy(\.isWhitespace) {
                    output = ""
                    removedLeadingBlock = true
                } else {
                    output = prefix
                }
            }
        }

        if removedLeadingBlock {
            while let first = output.first, first.isWhitespace {
                output.removeFirst()
            }
        }

        return output
    }

    /// Cleans raw LLM text into plain, speakable ASCII-friendly prose.
    /// Returns an empty string when the input has no meaningful words to say
    /// (e.g. punctuation-only, markdown divider, or code fence).
    public static func sanitize(_ raw: String) -> String {
        // 1. Strip complete, stray, and unclosed <think> / <thought> blocks.
        var text = stripThinkingBlocks(raw)

        // 2. Strip fenced code blocks (not meant to be read verbatim).
        text = replacingRegex(text, pattern: #"(?s)```.*?```"#, with: " ")
        text = text.replacingOccurrences(of: "```", with: " ")

        // 2b. Strip standalone JSON action/tool objects (e.g. `{"action":...}`,
        //     `{"actions":[...]}`, `{"name":...,"arguments":...}`) before URL/punctuation
        //     passes so raw model replies never slip into Piper synthesis.
        text = stripJSONActionObjects(text)

        // 2c. Strip leaked inline control tags (`[POINT:...]`, `[SHAPE:...]`,
        //     `[HIGHLIGHT:...]`, `[MOTION:...]`, `[e1]`..`[e999]`) before punctuation
        //     filtering so Drive/vision tags can never be spoken.
        text = controlTagRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(text.startIndex..., in: text),
            withTemplate: " "
        )

        // 3. Convert markdown links [label](url) to just their spoken label,
        //    then remove bare http(s):// and file:// URLs.
        text = replacingRegex(text, pattern: #"\[([^\]]+)\]\((?:https?|file)://[^\)]+\)"#, with: "$1")
        text = replacingRegex(text, pattern: #"(?i)\b(?:https?|file)://\S+"#, with: " ")

        // Bail out before expanding symbolic operators ("→", "&") if no words/digits remain.
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return ""
        }

        // 4. Normalize common Unicode typography and operators into speakable ASCII.
        let replacements: [(String, String)] = [
            ("\u{201C}", "\""), ("\u{201D}", "\""),
            ("\u{2018}", "'"),  ("\u{2019}", "'"),
            ("\u{2014}", ", "), ("\u{2013}", ", "),
            ("\u{2026}", "."),
            ("\u{2192}", " to "), ("=>", " to "), ("->", " to "),
            ("\u{2022}", " "),
            ("\u{00A0}", " "),
        ]
        for (target, replacement) in replacements {
            text = text.replacingOccurrences(of: target, with: replacement)
        }

        // 5. Strip markdown formatting markers (headings, list bullets, quotes, bold/italic/code).
        text = replacingRegex(text, pattern: #"(?m)^\s{0,3}#{1,6}\s+"#, with: "")
        text = replacingRegex(text, pattern: #"(?m)^\s*[-*+]\s+"#, with: "")
        text = replacingRegex(text, pattern: #"(?m)^\s*>\s?"#, with: "")
        text = replacingRegex(text, pattern: #"(?m)^\s*[-=_*]{3,}\s*$"#, with: " ")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "~~", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: "*", with: "")

        // 6. Expand email addresses and standalone web domains into speakable words
        //    before underscore/slash normalization so local parts like `bob_smith@gmail.com`
        //    stay intact and `espeak-ng` never trips on `.com` or `a/b`.
        text = expandEmailAddresses(text)
        text = expandStandaloneDomains(text)
        text = text.replacingOccurrences(of: "/", with: " ")

        // Make code-like underscores and symbol pairs speakable.
        text = replacingRegex(text, pattern: #"(?<=[A-Za-z0-9])_(?=[A-Za-z0-9])"#, with: " ")
        text = text.replacingOccurrences(of: "::", with: " ")
        text = text.replacingOccurrences(of: "&", with: " and ")

        // 7. Keep only ASCII letters/digits/punctuation plus Bengali script
        //    (and Bengali dari / conjunct joiners) supported by on-device TTS.
        let hasBengali = SpokenLanguageDetector.containsBengaliScript(text)
        var filtered = String()
        filtered.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isAllowed =
                (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x0980 && v <= 0x09FF) // Bengali block (letters, vowel signs, hasanta, digits)
                || v == 0x0964 || v == 0x0965 // Bengali dari (।) and double dari (॥)
                || (hasBengali && (v == 0x200C || v == 0x200D)) // ZWNJ / ZWJ for Bengali conjuncts
                || scalar == " " || scalar == "\n" || scalar == "\t"
                || scalar == "." || scalar == "," || scalar == "!" || scalar == "?"
                || scalar == ":" || scalar == ";" || scalar == "'" || scalar == "-"
                || scalar == "(" || scalar == ")" || scalar == "/" || scalar == "%"
            if isAllowed {
                filtered.unicodeScalars.append(scalar)
            } else {
                filtered.append(" ")
            }
        }

        // 8. Collapse repeated punctuation and whitespace.
        filtered = filtered.replacingOccurrences(of: "\u{0965}", with: "\u{0964}")
        filtered = replacingRegex(filtered, pattern: "\u{0964}{2,}", with: "\u{0964}")
        filtered = replacingRegex(filtered, pattern: #"\.{2,}"#, with: ".")
        filtered = replacingRegex(filtered, pattern: #"!{2,}"#, with: "!")
        filtered = replacingRegex(filtered, pattern: #"\?{2,}"#, with: "?")
        filtered = replacingRegex(filtered, pattern: #"-{2,}"#, with: ", ")
        filtered = replacingRegex(filtered, pattern: #"\s+"#, with: " ")
        filtered = filtered.trimmingCharacters(in: .whitespacesAndNewlines)

        // 9. Drop punctuation-only / bare single-digit list-marker fragments so
        //    Piper never synthesizes vocalized noise on empty phoneme inputs.
        if hasBengali {
            let speakableLetterOrDigitCount = filtered.unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || ($0.value >= 0x0980 && $0.value <= 0x09FF)
            }.count
            let bengaliLetterCount = filtered.unicodeScalars.filter {
                CharacterSet.letters.contains($0) && $0.value >= 0x0980 && $0.value <= 0x09FF
            }.count
            guard speakableLetterOrDigitCount >= 1 && bengaliLetterCount >= 1 else { return "" }
        } else {
            let alnumCount = filtered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            guard alnumCount >= 2 else { return "" }
            let letterCount = filtered.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            if letterCount == 0 {
                let strippedDigits = filtered.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
                guard strippedDigits >= 2 else { return "" }
            }
        }

        return filtered
    }

    /// Prepares text specifically for `vits-coqui-bn-custom_female`'s character
    /// vocabulary (`tokens.txt`, which covers Bengali letters, vowel signs, `০-৬`,
    /// `৮`, ZWNJ `\u{200C}`, `।`, `—`, `‘`, `’`, `.`, `?`, `-`, `!`, `|`, `,`, and
    /// space, while omitting `৭`, `৯`, ASCII digits `0-9`, `:`, `;`, `(`, `)`, `/`,
    /// `%`, and ASCII `'`).
    public static func prepareForBengaliVITS(_ text: String) -> String {
        var prepared = sanitize(text)
        guard !prepared.isEmpty else { return "" }

        let hasBengali = SpokenLanguageDetector.containsBengaliScript(prepared)

        var mapped = String()
        mapped.reserveCapacity(prepared.count + 16)
        for scalar in prepared.unicodeScalars {
            switch scalar.value {
            case 0x09ED: // ৭
                mapped.append(" সাত ")
            case 0x09EF: // ৯
                mapped.append(" নয় ")
            case 0x30 where hasBengali: mapped.append("০")
            case 0x31 where hasBengali: mapped.append("১")
            case 0x32 where hasBengali: mapped.append("২")
            case 0x33 where hasBengali: mapped.append("৩")
            case 0x34 where hasBengali: mapped.append("৪")
            case 0x35 where hasBengali: mapped.append("৫")
            case 0x36 where hasBengali: mapped.append("৬")
            case 0x37 where hasBengali: mapped.append(" সাত ")
            case 0x38 where hasBengali: mapped.append("৮")
            case 0x39 where hasBengali: mapped.append(" নয় ")
            case 0x3A, 0x3B, 0x28, 0x29: // : ; ( )
                mapped.append(", ")
            case 0x2F: // /
                mapped.append(" ")
            case 0x25: // %
                mapped.append(" শতাংশ ")
            case 0x27: // ASCII '
                mapped.append("\u{2019}")
            default:
                mapped.unicodeScalars.append(scalar)
            }
        }
        prepared = mapped

        prepared = replacingRegex(prepared, pattern: #"\s+"#, with: " ")
        prepared = replacingRegex(prepared, pattern: #"\s+([,।.?!])"#, with: "$1")
        prepared = replacingRegex(prepared, pattern: #"(?:,\s*){2,}"#, with: ", ")
        prepared = replacingRegex(prepared, pattern: #",\s*([।.?!])"#, with: "$1")
        prepared = prepared.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        prepared = replacingRegex(prepared, pattern: #"\s+"#, with: " ")
        return prepared.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sanitizes `text` and splits it into short, clean, punctuated chunks safe
    /// for Piper VITS synthesis. Returns `[]` when there is nothing speakable.
    public static func chunkForSynthesis(
        _ text: String,
        maxCharacters: Int = defaultMaxChunkCharacters
    ) -> [String] {
        let cleaned = sanitize(text)
        guard !cleaned.isEmpty else { return [] }
        let limit = max(60, maxCharacters)

        let rawSentences = splitSentences(cleaned)
        var chunks: [String] = []
        for sentence in rawSentences {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.count <= limit {
                if let finalized = finalizeChunk(trimmed) {
                    chunks.append(finalized)
                }
            } else {
                for piece in splitLongSentence(trimmed, maxCharacters: limit) {
                    if let finalized = finalizeChunk(piece) {
                        chunks.append(finalized)
                    }
                }
            }
        }
        return chunks
    }

    /// Upper bound on plausible speech duration (seconds) for a sanitized chunk.
    /// Used as a safety check against Piper VITS stochastic runaway-babble spikes.
    public static func maxPlausibleAudioDurationSeconds(for text: String) -> Double {
        let count = max(1, text.count)
        if SpokenLanguageDetector.containsBengaliScript(text) {
            return max(5.0, Double(count) / 2.5 + 3.5)
        }
        // Normal speech is ~12-18 chars/sec. Allowing 4.5 chars/sec + 3.0 s margin
        // never rejects legitimate slow speech while catching runaway 10+ s babble.
        return max(4.0, Double(count) / 4.5 + 3.0)
    }

    // MARK: - Private helpers

    private static func expandEmailAddresses(_ input: String) -> String {
        guard input.contains("@") else { return input }
        let matches = emailAddressRegex.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard !matches.isEmpty else { return input }

        var output = ""
        output.reserveCapacity(input.count + matches.count * 12)
        var cursor = input.startIndex
        for match in matches {
            guard let range = Range(match.range, in: input) else { continue }
            output += input[cursor..<range.lowerBound]
            let address = String(input[range])
            let parts = address.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let spokenLocal = speakAddressSegment(String(parts[0]))
                let spokenDomain = speakAddressSegment(String(parts[1]))
                output += "\(spokenLocal) at \(spokenDomain)"
            } else {
                output += address
            }
            cursor = range.upperBound
        }
        output += input[cursor...]
        return output
    }

    private static func speakAddressSegment(_ segment: String) -> String {
        segment
            .replacingOccurrences(of: ".", with: " dot ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    private static func expandStandaloneDomains(_ input: String) -> String {
        guard input.contains(".") else { return input }
        let matches = standaloneDomainRegex.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard !matches.isEmpty else { return input }

        var output = ""
        output.reserveCapacity(input.count + matches.count * 8)
        var cursor = input.startIndex
        for match in matches {
            guard let range = Range(match.range, in: input) else { continue }
            output += input[cursor..<range.lowerBound]
            let domain = String(input[range])
            output += domain.replacingOccurrences(of: ".", with: " dot ")
            cursor = range.upperBound
        }
        output += input[cursor...]
        return output
    }

    private static func replacingRegex(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func stripJSONActionObjects(_ input: String) -> String {
        guard input.contains("{") else { return input }

        var output = ""
        output.reserveCapacity(input.count)
        var cursor = input.startIndex

        while cursor < input.endIndex {
            guard let openIndex = input[cursor...].firstIndex(of: "{") else {
                output += input[cursor...]
                break
            }
            output += input[cursor..<openIndex]

            if let closeIndex = matchingJSONObjectEnd(in: input, from: openIndex) {
                let candidate = String(input[openIndex...closeIndex])
                if isActionOrToolJSONObject(candidate) {
                    output.append(" ")
                    cursor = input.index(after: closeIndex)
                    continue
                }
            }

            output.append("{")
            cursor = input.index(after: openIndex)
        }

        return output
    }

    private static func matchingJSONObjectEnd(in text: String, from openIndex: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = openIndex

        while index < text.endIndex {
            let ch = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return index
                    }
                }
            }
            index = text.index(after: index)
        }

        return nil
    }

    private static func isActionOrToolJSONObject(_ candidate: String) -> Bool {
        if let data = candidate.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
            if object["action"] != nil || object["actions"] != nil {
                return true
            }
            if object["name"] != nil && (object["arguments"] != nil || object["parameters"] != nil) {
                return true
            }
            if object["tool"] != nil || object["tool_call"] != nil || object["function"] != nil {
                return true
            }
            return false
        }

        let looksLikeObjectStart = candidate.range(
            of: #"^\{\s*""#,
            options: .regularExpression
        ) != nil
        guard looksLikeObjectStart else { return false }

        if candidate.range(of: #""(?:action|actions)"\s*:"#, options: .regularExpression) != nil {
            return true
        }
        if candidate.range(of: #""name"\s*:"#, options: .regularExpression) != nil,
           candidate.range(of: #""(?:arguments|parameters)"\s*:"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var sentences: [String] = []
        var start = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let isAsciiTerminator = (c == "." || c == "!" || c == "?")
            let isDari = (c == "\u{0964}")
            if (isAsciiTerminator || isDari), i + 1 < chars.count {
                let next = chars[i + 1]
                let shouldSplit: Bool
                if next.isWhitespace {
                    shouldSplit = true
                } else if isDari {
                    shouldSplit = next.unicodeScalars.first.map {
                        CharacterSet.letters.contains($0) && $0.value >= 0x0980 && $0.value <= 0x09FF
                    } ?? false
                } else {
                    shouldSplit = false
                }
                if shouldSplit {
                    let piece = String(chars[start...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { sentences.append(piece) }
                    i += 1
                    while i < chars.count && chars[i].isWhitespace { i += 1 }
                    start = i
                    continue
                }
            }
            i += 1
        }
        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { sentences.append(tail) }
        }
        return sentences
    }

    private static func splitLongSentence(_ sentence: String, maxCharacters: Int) -> [String] {
        var remaining = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [String] = []
        while remaining.count > maxCharacters {
            let prefix = String(remaining.prefix(maxCharacters))
            let splitIndex: String.Index
            if let comma = prefix.lastIndex(where: { $0 == "," || $0 == ";" || $0 == ":" }),
               prefix.distance(from: prefix.startIndex, to: comma) >= maxCharacters / 3 {
                splitIndex = prefix.index(after: comma)
            } else if let space = prefix.lastIndex(of: " "),
                      prefix.distance(from: prefix.startIndex, to: space) >= maxCharacters / 3 {
                splitIndex = space
            } else {
                splitIndex = prefix.endIndex
            }
            let head = String(prefix[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty { result.append(head) }
            let consumedCount = prefix.distance(from: prefix.startIndex, to: splitIndex)
            remaining = String(remaining.dropFirst(consumedCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !remaining.isEmpty { result.append(remaining) }
        return result
    }

    private static func finalizeChunk(_ chunk: String) -> String? {
        let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasBengali = SpokenLanguageDetector.containsBengaliScript(trimmed)
        if hasBengali {
            let bengaliLetters = trimmed.unicodeScalars.filter {
                CharacterSet.letters.contains($0) && $0.value >= 0x0980 && $0.value <= 0x09FF
            }.count
            guard bengaliLetters >= 1 else { return nil }
        } else {
            let alnum = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            guard alnum >= 2 else { return nil }
        }
        if let last = trimmed.last, last == "." || last == "!" || last == "?" || last == "\u{0964}" {
            return trimmed
        }
        return trimmed + (hasBengali ? "\u{0964}" : ".")
    }
}
