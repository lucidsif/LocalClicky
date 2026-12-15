//
//  AppSkillRegistry.swift
//  LocalBrainKit
//
//  Concise, per-app and per-site spatial, Accessibility, and keyboard-shortcut
//  hints injected into screen/grounding/Computer Use prompts across Studio Broker,
//  T3 Pi, and T3 Maple. Supports both built-in skills and optional user SKILL.md
//  overrides.
//

import Foundation

/// A concise, prompt-ready hint describing an app's or website's UI layout,
/// accessibility structure, and keyboard shortcuts.
public struct AppSkillHint: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let matchHosts: [String]
    public let matchBundleIDs: [String]
    public let content: String

    public init(
        id: String,
        displayName: String,
        matchHosts: [String] = [],
        matchBundleIDs: [String] = [],
        content: String
    ) {
        self.id = id
        self.displayName = displayName
        self.matchHosts = matchHosts
        self.matchBundleIDs = matchBundleIDs
        self.content = content
    }
}

public enum AppSkillRegistry {
    public static let maxPromptCharacters = 3500

    public static let builtInSkills: [AppSkillHint] = [
        AppSkillHint(
            id: "xcode",
            displayName: "Xcode",
            matchHosts: [],
            matchBundleIDs: ["com.apple.dt.Xcode"],
            content: "Left sidebar: Project Navigator (Cmd+1), Find (Cmd+Shift+F), Issues (Cmd+5). Top toolbar: Run (Cmd+R), Stop (Cmd+.), scheme/destination picker, and sidebar toggles. Right panel: Inspector (Cmd+Opt+0). Bottom pane: Debug/Console area (Cmd+Shift+Y). Quick Open: Cmd+Shift+O. Editor tabs sit above the source view."
        ),
        AppSkillHint(
            id: "safari",
            displayName: "Safari",
            matchHosts: [],
            matchBundleIDs: ["com.apple.Safari", "com.apple.SafariTechnologyPreview"],
            content: "Top bar: Back/Forward (Cmd+[ / Cmd+]), Sidebar toggle (Cmd+Shift+L), unified Smart Search / URL bar (Cmd+L), Reload (Cmd+R), Share, New Tab (Cmd+T). Tabs sit below or inline with the toolbar (Cmd+1..8, Ctrl+Tab). Find on page: Cmd+F. Reader view icon sits inside the address bar."
        ),
        AppSkillHint(
            id: "chrome",
            displayName: "Chrome",
            matchHosts: [],
            matchBundleIDs: [
                "com.google.Chrome",
                "com.brave.Browser",
                "com.microsoft.edgemac",
                "company.thebrowser.Browser",
            ],
            content: "Top strip: tab bar (Cmd+T new tab, Cmd+W close, Ctrl+Tab next, Cmd+1..8 jump). Toolbar below: Back (Cmd+[), Forward (Cmd+]), Reload (Cmd+R), Omnibox address/search bar (Cmd+L), extensions, profile, and three-dot menu (top-right). Find: Cmd+F. Zoom: Cmd+= / Cmd+- / Cmd+0."
        ),
        AppSkillHint(
            id: "finder",
            displayName: "Finder",
            matchHosts: [],
            matchBundleIDs: ["com.apple.finder"],
            content: "Left sidebar: Favorites (Recents, Applications, Desktop, Documents, Downloads) and iCloud/Locations. Top toolbar: Back/Forward (Cmd+[ / Cmd+]), View switcher (Icons/List/Columns/Gallery, Cmd+1..4), Sort, Action menu, and Search (Cmd+F). Go to Folder: Cmd+Shift+G. Quick Look: Space. Rename: Return."
        ),
        AppSkillHint(
            id: "mail",
            displayName: "Mail",
            matchHosts: [],
            matchBundleIDs: ["com.apple.mail"],
            content: "Left sidebar: Mailboxes (Inbox, VIPs, Drafts, Sent). Middle column: message list with unread dots and filter button. Right pane: message viewer. Top toolbar: Compose (Cmd+N), Reply (Cmd+R), Reply All (Cmd+Shift+R), Forward, Archive, Delete, Search (Cmd+Opt+F). Never press Send without user consent."
        ),
        AppSkillHint(
            id: "gmail",
            displayName: "Gmail",
            matchHosts: ["mail.google.com"],
            matchBundleIDs: [],
            content: "Top-left Compose button opens a floating draft card (bottom-right) with To, Subject, body, and blue Send button (never click Send without confirmation). Left rail: Inbox, Starred, Sent, Drafts, Labels. Top center: search bar (press /). Inside a thread: Back, Archive, Delete, Reply/Forward buttons."
        ),
        AppSkillHint(
            id: "github",
            displayName: "GitHub",
            matchHosts: ["github.com"],
            matchBundleIDs: [],
            content: "Top bar: repo switcher, search (/), notifications, and profile menu. Repo tabs below header: Code, Issues, Pull requests, Actions, Projects, Settings. In Code view: branch selector (top-left), file tree, and green Code button. In PRs/Issues: filter bar, list rows, and Review changes / Comment controls."
        ),
        AppSkillHint(
            id: "slack",
            displayName: "Slack",
            matchHosts: ["app.slack.com"],
            matchBundleIDs: ["com.tinyspeck.slackmacgap"],
            content: "Far-left rail: workspace switcher. Left sidebar: Channels and Direct Messages; Quick Switcher is Cmd+K. Top bar: global search (Cmd+G) and history arrows. Main pane: message stream with hover reaction/thread toolbar and bottom message composer (Enter sends; avoid submitting without user consent)."
        ),
        AppSkillHint(
            id: "figma",
            displayName: "Figma",
            matchHosts: ["www.figma.com", "figma.com"],
            matchBundleIDs: ["com.figma.Desktop"],
            content: "Top/bottom toolbar: Move (V), Frame (F), Shapes (R/O/L), Pen (P), Text (T), Comment (C), Hand (H). Left panel: Layers, Pages, and Assets (Cmd+\\ toggles UI). Center: infinite canvas (Zoom Cmd+= / Cmd+- / Shift+0 for 100%, Shift+1 fit). Right panel: Design, Prototype, and Inspect properties."
        ),
        AppSkillHint(
            id: "terminal",
            displayName: "Terminal",
            matchHosts: [],
            matchBundleIDs: [
                "com.apple.Terminal",
                "com.googlecode.iterm2",
                "com.mitchellh.ghostty",
            ],
            content: "Window shows tab bar at top (Cmd+T new tab, Cmd+Shift+[ / ] or Ctrl+Tab switch tabs) and live shell buffer below. Clear screen: Cmd+K. Find in scrollback: Cmd+F. Zoom text: Cmd+= / Cmd+- / Cmd+0. Note: automated Drive actions must never execute arbitrary shell commands."
        ),
    ]

    /// Parses a `SKILL.md` document with optional `---` YAML frontmatter supporting
    /// `name:`, `id:`, `hosts:`, and `bundle_ids:`. Trims and caps the body at `maxPromptCharacters`.
    public static func parseSkillMarkdown(_ markdown: String, fallbackID: String) -> AppSkillHint? {
        let normalizedNewlines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let strippedBOM = normalizedNewlines.hasPrefix("\u{FEFF}")
            ? String(normalizedNewlines.dropFirst())
            : normalizedNewlines

        var skillID = fallbackID.trimmingCharacters(in: .whitespacesAndNewlines)
        var displayName = skillID
        var hosts: [String] = []
        var bundleIDs: [String] = []
        var body = strippedBOM

        let lines = strippedBOM.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var closingIndex: Int?
            for idx in 1..<lines.count {
                let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                if trimmed == "---" || trimmed == "..." {
                    closingIndex = idx
                    break
                }
            }

            if let closingIndex {
                let frontmatterLines = Array(lines[1..<closingIndex])
                let parsed = parseFrontmatter(frontmatterLines)
                if let parsedID = parsed.id, !parsedID.isEmpty {
                    skillID = parsedID
                }
                if let parsedName = parsed.name, !parsedName.isEmpty {
                    displayName = parsedName
                }
                hosts = parsed.hosts
                bundleIDs = parsed.bundleIDs
                body = lines[(closingIndex + 1)...].joined(separator: "\n")
            }
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return nil }

        let cappedBody = trimmedBody.count > maxPromptCharacters
            ? String(trimmedBody.prefix(maxPromptCharacters))
            : trimmedBody

        let finalID = skillID.isEmpty ? "skill" : skillID
        let finalName = displayName.isEmpty ? finalID : displayName

        return AppSkillHint(
            id: finalID,
            displayName: finalName,
            matchHosts: hosts,
            matchBundleIDs: bundleIDs,
            content: cappedBody
        )
    }

    /// Scans immediate subdirectories of `directory` for `SKILL.md` files.
    /// Returns `[]` cleanly when the directory does not exist or cannot be read.
    public static func loadUserSkills(from directory: URL) -> [AppSkillHint] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let sortedDirs = entries
            .filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }

        var skills: [AppSkillHint] = []
        for subdir in sortedDirs {
            let skillFile = subdir.appendingPathComponent("SKILL.md", isDirectory: false)
            guard fm.fileExists(atPath: skillFile.path),
                  let raw = try? String(contentsOf: skillFile, encoding: .utf8),
                  let parsed = parseSkillMarkdown(raw, fallbackID: subdir.lastPathComponent) else {
                continue
            }
            skills.append(parsed)
        }
        return skills
    }

    /// Resolves the best matching skill by precedence:
    /// 1) host match in `extraSkills`
    /// 2) host match in `builtInSkills`
    /// 3) bundleID match in `extraSkills`
    /// 4) bundleID match in `builtInSkills`
    public static func resolve(
        bundleID: String?,
        pageHost: String?,
        extraSkills: [AppSkillHint] = []
    ) -> AppSkillHint? {
        if let normalizedHost = normalizeHost(pageHost) {
            if let extraHostMatch = extraSkills.first(where: { skillMatchesHost($0, host: normalizedHost) }) {
                return extraHostMatch
            }
            if let builtInHostMatch = builtInSkills.first(where: { skillMatchesHost($0, host: normalizedHost) }) {
                return builtInHostMatch
            }
        }

        if let normalizedBundle = normalizeBundleID(bundleID) {
            if let extraBundleMatch = extraSkills.first(where: { skillMatchesBundleID($0, bundleID: normalizedBundle) }) {
                return extraBundleMatch
            }
            if let builtInBundleMatch = builtInSkills.first(where: { skillMatchesBundleID($0, bundleID: normalizedBundle) }) {
                return builtInBundleMatch
            }
        }

        return nil
    }

    /// Formats a concise prompt block for the resolved skill, strictly capped at `maxPromptCharacters`.
    public static func promptBlock(
        bundleID: String?,
        pageHost: String?,
        extraSkills: [AppSkillHint] = []
    ) -> String? {
        guard let skill = resolve(bundleID: bundleID, pageHost: pageHost, extraSkills: extraSkills) else {
            return nil
        }
        let trimmedContent = skill.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return nil }

        let header = "App context (\(skill.displayName)):\n"
        let full = header + trimmedContent
        if full.count <= maxPromptCharacters {
            return full
        }
        return String(full.prefix(maxPromptCharacters))
    }

    // MARK: - Matching & Parsing Helpers

    private struct ParsedFrontmatter {
        var id: String?
        var name: String?
        var hosts: [String] = []
        var bundleIDs: [String] = []
    }

    private static func parseFrontmatter(_ lines: [String]) -> ParsedFrontmatter {
        var result = ParsedFrontmatter()
        var activeListKey: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed == "-" {
                let item = stripQuotes(String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces))
                guard !item.isEmpty else { continue }
                switch activeListKey {
                case "hosts":
                    result.hosts.append(item)
                case "bundle_ids", "bundleids":
                    result.bundleIDs.append(item)
                default:
                    break
                }
                continue
            }

            guard let colon = trimmed.firstIndex(of: ":") else {
                activeListKey = nil
                continue
            }

            let key = String(trimmed[..<colon])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let rawValue = String(trimmed[trimmed.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)

            switch key {
            case "id":
                activeListKey = nil
                let val = stripQuotes(rawValue)
                if !val.isEmpty { result.id = val }
            case "name":
                activeListKey = nil
                let val = stripQuotes(rawValue)
                if !val.isEmpty { result.name = val }
            case "hosts":
                if rawValue.isEmpty {
                    activeListKey = "hosts"
                } else {
                    activeListKey = nil
                    result.hosts.append(contentsOf: parseInlineList(rawValue))
                }
            case "bundle_ids", "bundleids":
                if rawValue.isEmpty {
                    activeListKey = "bundle_ids"
                } else {
                    activeListKey = nil
                    result.bundleIDs.append(contentsOf: parseInlineList(rawValue))
                }
            default:
                activeListKey = nil
            }
        }

        return result
    }

    private static func parseInlineList(_ raw: String) -> [String] {
        var inner = raw.trimmingCharacters(in: .whitespaces)
        if inner.hasPrefix("[") && inner.hasSuffix("]") {
            inner = String(inner.dropFirst().dropLast())
        }
        return inner
            .split(separator: ",")
            .map { stripQuotes(String($0).trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    private static func stripQuotes(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func normalizeHost(_ raw: String?) -> String? {
        guard var host = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return nil
        }
        if let schemeRange = host.range(of: "://") {
            host = String(host[schemeRange.upperBound...])
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host.isEmpty ? nil : host
    }

    private static func normalizeBundleID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func skillMatchesHost(_ skill: AppSkillHint, host: String) -> Bool {
        for rawPattern in skill.matchHosts {
            var pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { continue }

            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(2))
                guard !suffix.isEmpty else { continue }
                if host == suffix || host.hasSuffix("." + suffix) {
                    return true
                }
            } else {
                if let normalizedPattern = normalizeHost(pattern) {
                    pattern = normalizedPattern
                }
                if host == pattern || host.hasSuffix("." + pattern) {
                    return true
                }
            }
        }
        return false
    }

    private static func skillMatchesBundleID(_ skill: AppSkillHint, bundleID: String) -> Bool {
        skill.matchBundleIDs.contains { candidate in
            normalizeBundleID(candidate) == bundleID
        }
    }
}
