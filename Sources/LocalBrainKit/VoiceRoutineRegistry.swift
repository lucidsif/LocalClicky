//
//  VoiceRoutineRegistry.swift
//  LocalBrainKit
//
//  Zero-LLM user-authored voice routines (`shortcuts.md`) and exact-host browser
//  tab reuse matching for < 1 ms repeated commands without sacrificing RiskGate safety.
//

import Foundation

public enum VoiceRoutineAction: Equatable, Sendable {
    case openURL(URL)
    case openApp(String)
    case keyCombo(String)
    case driveTask(String)
}

public struct VoiceRoutine: Equatable, Sendable {
    public let phrase: String
    public let normalizedPhrase: String
    public let action: VoiceRoutineAction

    public init(phrase: String, action: VoiceRoutineAction) {
        self.phrase = phrase
        self.normalizedPhrase = VoiceRoutineRegistry.normalizePhrase(phrase)
        self.action = action
    }
}

public enum VoiceRoutineRegistry {
    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LocalClicky/shortcuts.md")
    }

    private static let blockedKeyCombos: Set<String> = [
        "cmd+q",
        "command+q",
        "cmd+option+esc",
        "cmd+opt+esc",
        "cmd+shift+q",
        "cmd+delete",
        "cmd+backspace",
    ]

    private static let strippedLeadIns: [String] = [
        "hey clicky ",
        "clicky ",
        "please ",
        "can you ",
        "could you ",
    ]

    /// Normalizes a spoken phrase for deterministic O(N) routine matching.
    public static func normalizePhrase(_ raw: String) -> String {
        var lowered = raw
            .lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        for _ in 0..<2 {
            var changed = false
            for prefix in strippedLeadIns where lowered.hasPrefix(prefix) {
                lowered = String(lowered.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
            if !changed { break }
        }
        return lowered
    }

    /// Loads `shortcuts.md` only when present on disk (zero read overhead when absent).
    public static func loadIfPresent(at url: URL = defaultFileURL) -> [VoiceRoutine] {
        guard FileManager.default.fileExists(atPath: url.path),
              let content = try? String(contentsOf: url, encoding: .utf8),
              !content.isEmpty else {
            return []
        }
        return parse(content)
    }

    /// Parses Markdown routine lines:
    ///   - "check mail" -> open_url https://mail.google.com
    ///   - "morning notes" -> open_app Notes
    ///   - "new tab" -> key cmd+t
    ///   - "daily standup" -> drive open Notes and create a standup note
    public static func parse(_ markdown: String) -> [VoiceRoutine] {
        var routines: [VoiceRoutine] = []
        var seenPhrases = Set<String>()

        for rawLine in markdown.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let separator: String
            if line.contains("->") {
                separator = "->"
            } else if line.contains("=>") {
                separator = "=>"
            } else {
                continue
            }

            guard let sepRange = line.range(of: separator) else { continue }
            var rawPhrase = String(line[..<sepRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawRHS = String(line[sepRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if (rawPhrase.hasPrefix("\"") && rawPhrase.hasSuffix("\""))
                || (rawPhrase.hasPrefix("'") && rawPhrase.hasSuffix("'")) {
                rawPhrase = String(rawPhrase.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let normalized = normalizePhrase(rawPhrase)
            guard !normalized.isEmpty, !seenPhrases.contains(normalized) else { continue }
            guard let action = parseAction(rawRHS) else { continue }

            seenPhrases.insert(normalized)
            routines.append(VoiceRoutine(phrase: rawPhrase, action: action))
        }
        return routines
    }

    private static func parseAction(_ rhs: String) -> VoiceRoutineAction? {
        let trimmed = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2 else { return nil }
        let verb = parts[0].lowercased()
        let arg = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !arg.isEmpty else { return nil }

        switch verb {
        case "open_url", "url":
            guard let url = URL(string: arg),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host,
                  !host.isEmpty else {
                return nil
            }
            return .openURL(url)
        case "open_app", "app":
            guard RiskGate.blockedAppReason(for: "", appName: arg) == nil else {
                return nil
            }
            return .openApp(arg)
        case "key", "shortcut":
            let normalizedCombo = arg.lowercased().replacingOccurrences(of: " ", with: "")
            guard !normalizedCombo.isEmpty, !blockedKeyCombos.contains(normalizedCombo) else {
                return nil
            }
            return .keyCombo(normalizedCombo)
        case "drive", "task":
            return .driveTask(arg)
        default:
            return nil
        }
    }

    /// Returns the first matching routine for a spoken transcript, or `nil`.
    public static func match(_ transcript: String, in routines: [VoiceRoutine]) -> VoiceRoutine? {
        guard !routines.isEmpty else { return nil }
        let normalized = normalizePhrase(transcript)
        guard !normalized.isEmpty else { return nil }
        return routines.first { $0.normalizedPhrase == normalized }
    }
}

/// Exact-host browser tab reuse matcher (ignoring `www.` prefix, path, query, and fragment).
public enum BrowserTabReuseMatcher {
    public static func normalizedHost(of urlString: String) -> String? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              var host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host.isEmpty ? nil : host
    }

    public static func shouldReuseTab(existingURL: String, targetURL: String) -> Bool {
        guard let existingHost = normalizedHost(of: existingURL),
              let targetHost = normalizedHost(of: targetURL) else {
            return false
        }
        return existingHost == targetHost
    }
}
