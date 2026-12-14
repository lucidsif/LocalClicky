//
//  ChatHistory.swift
//  LocalBrainKit
//
//  Pure, UI-independent conversation history store backing both the top-center
//  Chat History notch (up to 50 visible turns) and bounded LLM prompt context
//  (last 10 completed exchanges). Foundation only, no AppKit.
//

import Foundation

/// How the user supplied a chat history turn.
public enum ChatInputSource: String, Codable, Equatable, Sendable {
    case voice
    case text
    case liveCompanion
}

/// A single user/assistant turn displayed in the Chat History notch and optionally
/// fed back as bounded conversation context on subsequent LLM turns.
public struct ChatHistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let userText: String
    public var assistantText: String
    public var routeLabel: String
    public var backendShortName: String?
    public var modelName: String?
    public var latencyMs: Int?
    public var isStreaming: Bool
    public let isLiveCompanion: Bool
    public let inputSource: ChatInputSource

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case userText
        case assistantText
        case routeLabel
        case backendShortName
        case modelName
        case latencyMs
        case isStreaming
        case isLiveCompanion
        case inputSource
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        userText: String,
        assistantText: String = "",
        routeLabel: String = "Chat",
        backendShortName: String? = nil,
        modelName: String? = nil,
        latencyMs: Int? = nil,
        isStreaming: Bool = false,
        isLiveCompanion: Bool = false,
        inputSource: ChatInputSource? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.userText = userText
        self.assistantText = assistantText
        self.routeLabel = routeLabel
        self.backendShortName = backendShortName
        self.modelName = modelName
        self.latencyMs = latencyMs
        self.isStreaming = isStreaming
        self.isLiveCompanion = isLiveCompanion
        self.inputSource = inputSource ?? (isLiveCompanion ? .liveCompanion : .voice)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
        self.userText = try container.decode(String.self, forKey: .userText)
        self.assistantText = try container.decode(String.self, forKey: .assistantText)
        self.routeLabel = try container.decode(String.self, forKey: .routeLabel)
        self.backendShortName = try container.decodeIfPresent(String.self, forKey: .backendShortName)
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
        self.latencyMs = try container.decodeIfPresent(Int.self, forKey: .latencyMs)
        self.isStreaming = try container.decode(Bool.self, forKey: .isStreaming)
        let live = try container.decode(Bool.self, forKey: .isLiveCompanion)
        self.isLiveCompanion = live
        self.inputSource = try container.decodeIfPresent(ChatInputSource.self, forKey: .inputSource)
            ?? (live ? .liveCompanion : .voice)
    }
}

/// Bounded in-memory store of visual chat history turns with live-streaming lifecycle
/// helpers, display sanitization, clipboard formatting, and bounded prompt slicing.
public struct ChatHistoryStore: Equatable, Sendable {
    public static let maxDisplayEntries = 50
    public static let maxPromptContextExchanges = 10

    private static let controlTagRegex = try! NSRegularExpression(
        pattern: #"\[(?:POINT|SHAPE|HIGHLIGHT|MOTION|STEP)\b[^\[\]]*\]"#,
        options: [.caseInsensitive]
    )
    private static let trailingPartialControlTagRegex = try! NSRegularExpression(
        pattern: #"\[(?:POINT|SHAPE|HIGHLIGHT|MOTION|STEP)\s*[:=][^\[\]]*$"#,
        options: [.caseInsensitive]
    )
    private static let excessBlankLinesRegex = try! NSRegularExpression(
        pattern: #"\n[ \t]*\n(?:[ \t]*\n)+"#,
        options: []
    )

    public private(set) var entries: [ChatHistoryEntry] = []

    public init(entries: [ChatHistoryEntry] = []) {
        if entries.count > Self.maxDisplayEntries {
            self.entries = Array(entries.suffix(Self.maxDisplayEntries))
        } else {
            self.entries = entries
        }
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public var latestEntry: ChatHistoryEntry? { entries.last }

    /// Cleans raw/streaming model output for visual display in the Chat History notch:
    /// strips `<think>` blocks, `[POINT:...]`, `[SHAPE:...]`, `[HIGHLIGHT:...]`, `[MOTION:...]`,
    /// and `[STEP:...]` tags, and collapses extraneous blank lines cleanly while preserving
    /// English and Bengali Unicode.
    public static func sanitizeDisplayText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        // 1. Strip `<think>` / `<thought>` reasoning blocks (including unclosed streaming tags).
        var text = SpokenTextSanitizer.stripThinkingBlocks(raw)

        // 2. Strip complete control tags while preserving surrounding line breaks cleanly.
        text = stripMatches(of: controlTagRegex, from: text)

        // 3. Hold back an incomplete trailing control tag mid-stream (e.g. `[POINT:120,`).
        let trailingRange = NSRange(text.startIndex..., in: text)
        if let match = trailingPartialControlTagRegex.firstMatch(in: text, range: trailingRange),
           let swiftRange = Range(match.range, in: text) {
            text.removeSubrange(swiftRange)
        }

        // 4. Also let PointingTagParser catch bare `[x1,y1,x2,y2:label]` boxes without touching prose.
        text = PointingTagParser.parse(from: text).spokenText

        // 5. Normalize line endings, tidy per-line trailing spaces, and collapse 3+ blank lines.
        text = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let cleanedLines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                var s = String(line)
                while let last = s.last, last == " " || last == "\t" {
                    s.removeLast()
                }
                return s
            }
        text = cleanedLines.joined(separator: "\n")

        let fullRange = NSRange(text.startIndex..., in: text)
        text = excessBlankLinesRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: fullRange,
            withTemplate: "\n\n"
        )

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Normalizes typed chat input from the top-center notch: converts CRLF/CR to LF,
    /// trims outer whitespace/newlines, collapses 3+ consecutive newlines to 2, and
    /// returns `nil` if the trimmed result is empty.
    public static func normalizeTypedInput(_ raw: String) -> String? {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let fullRange = NSRange(text.startIndex..., in: text)
        text = excessBlankLinesRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: fullRange,
            withTemplate: "\n\n"
        )
        return text.isEmpty ? nil : text
    }

    @discardableResult
    public mutating func beginStreamingTurn(
        userText: String,
        routeLabel: String = "Chat",
        backendShortName: String? = nil,
        modelName: String? = nil,
        isLiveCompanion: Bool = false,
        inputSource: ChatInputSource? = nil,
        timestamp: Date = Date()
    ) -> UUID {
        let entry = ChatHistoryEntry(
            id: UUID(),
            timestamp: timestamp,
            userText: userText.trimmingCharacters(in: .whitespacesAndNewlines),
            assistantText: "",
            routeLabel: routeLabel,
            backendShortName: backendShortName,
            modelName: modelName,
            latencyMs: nil,
            isStreaming: true,
            isLiveCompanion: isLiveCompanion,
            inputSource: inputSource
        )
        entries.append(entry)
        trimToMaxDisplayEntries()
        return entry.id
    }

    public mutating func updateStreamingReply(
        id: UUID,
        partialRawText: String,
        routeLabel: String? = nil
    ) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].assistantText = Self.sanitizeDisplayText(partialRawText)
        if let routeLabel {
            entries[index].routeLabel = routeLabel
        }
    }

    public mutating func finishStreamingTurn(
        id: UUID,
        finalText: String,
        routeLabel: String? = nil,
        backendShortName: String? = nil,
        modelName: String? = nil,
        latencyMs: Int? = nil
    ) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let sanitizedFinal = Self.sanitizeDisplayText(finalText)
        let resolvedText = sanitizedFinal.isEmpty
            ? Self.sanitizeDisplayText(entries[index].assistantText)
            : sanitizedFinal

        guard !resolvedText.isEmpty else {
            entries.remove(at: index)
            return
        }

        entries[index].assistantText = resolvedText
        entries[index].isStreaming = false
        if let routeLabel {
            entries[index].routeLabel = routeLabel
        }
        if let backendShortName {
            entries[index].backendShortName = backendShortName
        }
        if let modelName {
            entries[index].modelName = modelName
        }
        if let latencyMs {
            entries[index].latencyMs = latencyMs
        }
    }

    public mutating func cancelStreamingTurn(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[index].assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries.remove(at: index)
        } else {
            entries[index].isStreaming = false
        }
    }

    @discardableResult
    public mutating func appendCompletedTurn(
        userText: String,
        assistantText: String,
        routeLabel: String = "Chat",
        backendShortName: String? = nil,
        modelName: String? = nil,
        latencyMs: Int? = nil,
        isLiveCompanion: Bool = false,
        inputSource: ChatInputSource? = nil,
        timestamp: Date = Date()
    ) -> UUID {
        let entry = ChatHistoryEntry(
            id: UUID(),
            timestamp: timestamp,
            userText: userText.trimmingCharacters(in: .whitespacesAndNewlines),
            assistantText: Self.sanitizeDisplayText(assistantText),
            routeLabel: routeLabel,
            backendShortName: backendShortName,
            modelName: modelName,
            latencyMs: latencyMs,
            isStreaming: false,
            isLiveCompanion: isLiveCompanion,
            inputSource: inputSource
        )
        entries.append(entry)
        trimToMaxDisplayEntries()
        return entry.id
    }

    /// Returns the last `maxPromptContextExchanges` (10) completed non-empty exchanges
    /// for LLM conversation history, keeping prompt token usage bounded.
    public func promptExchanges() -> [TurnHistoryExchange] {
        let completed = entries.filter { entry in
            !entry.isStreaming
                && !entry.userText.isEmpty
                && !entry.assistantText.isEmpty
        }
        return completed
            .suffix(Self.maxPromptContextExchanges)
            .map { entry in
                TurnHistoryExchange(
                    userTranscript: entry.userText,
                    assistantResponse: entry.assistantText
                )
            }
    }

    /// Formats the full visible history cleanly for clipboard export ("Copy All").
    public func formattedTranscriptForClipboard() -> String {
        entries
            .map { entry in
                "You: \(entry.userText)\nLocalClicky (\(entry.routeLabel)): \(entry.assistantText)"
            }
            .joined(separator: "\n\n")
    }

    public mutating func clear() {
        entries.removeAll()
    }

    // MARK: - Private helpers

    private mutating func trimToMaxDisplayEntries() {
        if entries.count > Self.maxDisplayEntries {
            entries.removeFirst(entries.count - Self.maxDisplayEntries)
        }
    }

    private static func stripMatches(of regex: NSRegularExpression, from text: String) -> String {
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            output += text[cursor..<range.lowerBound]
            cursor = range.upperBound

            // Collapse duplicate horizontal spaces left behind around an inline tag,
            // while preserving newlines so multi-paragraph formatting stays intact.
            let precededByHorizontalSpaceOrLineStart = output.isEmpty
                || output.last == " "
                || output.last == "\t"
                || output.last == "\n"
            if precededByHorizontalSpaceOrLineStart {
                while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
                    cursor = text.index(after: cursor)
                }
            }
        }
        output += text[cursor...]
        return output
    }
}
