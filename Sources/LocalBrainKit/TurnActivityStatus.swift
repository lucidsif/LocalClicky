//
//  TurnActivityStatus.swift
//  LocalBrainKit
//
//  Pure status model and formatting helpers for live turn activity pills
//  (page reading, screen/ink inspection, web search, thinking, sketching,
//  and visual stage construction).
//

import Foundation

public enum TurnActivityKind: String, Equatable, Sendable {
    case readingPage
    case pageReady
    case pageFallback
    case readingScreen
    case webSearch
    case thinking
    case sketching
    case visualStage
}

public struct TurnActivityStatus: Equatable, Sendable {
    public let kind: TurnActivityKind
    public let iconName: String
    public let text: String
    public let shortText: String
    public let isNetworkCall: Bool

    public init(
        kind: TurnActivityKind,
        iconName: String,
        text: String,
        shortText: String,
        isNetworkCall: Bool = false
    ) {
        self.kind = kind
        self.iconName = iconName
        self.text = text
        self.shortText = shortText
        self.isNetworkCall = isNetworkCall
    }

    public static func readingBrowserPage(appName: String) -> TurnActivityStatus {
        let app = sanitizedAppName(appName, fallback: "browser")
        return TurnActivityStatus(
            kind: .readingPage,
            iconName: "doc.text.magnifyingglass",
            text: "Reading \(app) page…",
            shortText: "Reading \(app)…",
            isNetworkCall: false
        )
    }

    public static func browserPageReady(
        appName: String,
        characterCount: Int,
        host: String? = nil,
        backendLabel: String? = nil
    ) -> TurnActivityStatus {
        let app = sanitizedAppName(appName, fallback: "browser")
        let formatted = formatCharacterCount(characterCount)
        let cleanHost = sanitizedHost(host)
        let cleanBackend = trimmedNonEmpty(backendLabel)
        let thinkingPart = cleanBackend.map { "Thinking (\($0))…" } ?? "Thinking…"

        let maxPillCharacters = 48
        let text: String
        if let cleanHost {
            let withHost = "Read \(app) · \(cleanHost) (\(formatted)) · \(thinkingPart)"
            if withHost.count <= maxPillCharacters {
                text = withHost
            } else {
                text = compactPageReadyText(
                    app: app,
                    formatted: formatted,
                    thinkingPart: thinkingPart,
                    hasBackend: cleanBackend != nil,
                    limit: maxPillCharacters
                )
            }
        } else {
            text = compactPageReadyText(
                app: app,
                formatted: formatted,
                thinkingPart: thinkingPart,
                hasBackend: cleanBackend != nil,
                limit: maxPillCharacters
            )
        }

        return TurnActivityStatus(
            kind: .pageReady,
            iconName: "doc.text.fill",
            text: text,
            shortText: "Read \(app)",
            isNetworkCall: false
        )
    }

    public static func browserPageUnavailable(appName: String) -> TurnActivityStatus {
        let app = sanitizedAppName(appName, fallback: "browser")
        return TurnActivityStatus(
            kind: .pageFallback,
            iconName: "exclamationmark.triangle",
            text: "Couldn't read \(app) page · Using screen…",
            shortText: "Page unavailable",
            isNetworkCall: false
        )
    }

    public static func searchingWeb(
        alsoHasPage: Bool = false,
        appName: String? = nil
    ) -> TurnActivityStatus {
        let text: String
        if alsoHasPage {
            let pageSource = trimmedNonEmpty(appName) ?? "page"
            text = "Read \(pageSource) · Searching the web…"
        } else {
            text = "Searching the web…"
        }
        return TurnActivityStatus(
            kind: .webSearch,
            iconName: "globe",
            text: text,
            shortText: "Searching web…",
            isNetworkCall: true
        )
    }

    public static func checkingWeather() -> TurnActivityStatus {
        TurnActivityStatus(
            kind: .webSearch,
            iconName: "cloud.sun",
            text: "Checking the weather…",
            shortText: "Checking weather…",
            isNetworkCall: true
        )
    }

    public static func readingScreen(isCircledInk: Bool) -> TurnActivityStatus {
        TurnActivityStatus(
            kind: .readingScreen,
            iconName: isCircledInk ? "highlighter" : "eye",
            text: isCircledInk ? "Reading circled area…" : "Reading screen…",
            shortText: isCircledInk ? "Reading mark…" : "Reading screen…",
            isNetworkCall: false
        )
    }

    public static func thinking(
        backendShortName: String,
        contextNote: String? = nil
    ) -> TurnActivityStatus {
        let cleanBackend = trimmedNonEmpty(backendShortName)
        let thinkingLabel = cleanBackend.map { "Thinking (\($0))…" } ?? "Thinking…"
        let text: String
        if let note = trimmedNonEmpty(contextNote) {
            text = "\(note) · \(thinkingLabel)"
        } else {
            text = thinkingLabel
        }
        return TurnActivityStatus(
            kind: .thinking,
            iconName: "sparkles",
            text: text,
            shortText: thinkingLabel,
            isNetworkCall: false
        )
    }

    public static func sketching() -> TurnActivityStatus {
        TurnActivityStatus(
            kind: .sketching,
            iconName: "scribble.variable",
            text: "Drawing sketch…",
            shortText: "Sketching…",
            isNetworkCall: false
        )
    }

    public static func buildingVisualStage(is3D: Bool) -> TurnActivityStatus {
        TurnActivityStatus(
            kind: .visualStage,
            iconName: is3D ? "cube.transparent" : "play.rectangle",
            text: is3D ? "Building 3D stage…" : "Building visual stage…",
            shortText: is3D ? "Building 3D…" : "Building stage…",
            isNetworkCall: false
        )
    }

    public static func formatCharacterCount(_ count: Int) -> String {
        let safe = max(0, count)
        guard safe >= 1_000 else { return "\(safe)" }
        let formatted = String(
            format: "%.1fk",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(safe) / 1_000.0
        )
        if formatted.hasSuffix(".0k") {
            return String(formatted.dropLast(3)) + "k"
        }
        return formatted
    }

    // MARK: - Private helpers

    private static func compactPageReadyText(
        app: String,
        formatted: String,
        thinkingPart: String,
        hasBackend: Bool,
        limit: Int
    ) -> String {
        let full = "Read \(app) (\(formatted) chars) · \(thinkingPart)"
        if full.count <= limit || !hasBackend {
            return full
        }
        let compact = "Read \(app) (\(formatted)) · \(thinkingPart)"
        if compact.count <= limit {
            return compact
        }
        return "Read \(app) (\(formatted) chars) · Thinking…"
    }

    private static func sanitizedAppName(_ raw: String, fallback: String) -> String {
        trimmedNonEmpty(raw) ?? fallback
    }

    private static func sanitizedHost(_ raw: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(raw) else { return nil }
        if let parsed = BrowserPageContext.normalizedHost(from: trimmed) {
            return parsed
        }
        if !trimmed.contains("://"),
           !trimmed.contains("/"),
           !trimmed.contains(where: \.isWhitespace) {
            return BrowserPageContext.normalizedHost(from: "https://\(trimmed)")
        }
        return nil
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
