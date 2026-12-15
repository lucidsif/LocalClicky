//
//  DriveTrustPolicy.swift
//  LocalBrainKit
//
//  Per-app and per-host trust allowlist for Drive / Computer Use runs, with an
//  ironclad safety gate so SendGuard actions, destructive/payment/credential
//  prompts, and off-limits system apps can NEVER be auto-approved.
//

import Foundation

public struct DriveTrustPolicy: Equatable, Sendable, Codable {
    public var trustedBundleIDs: Set<String>
    public var trustedHosts: Set<String>

    public init(trustedBundleIDs: Set<String> = [], trustedHosts: Set<String> = []) {
        self.trustedBundleIDs = Set(trustedBundleIDs.compactMap(Self.normalizeBundleID))
        self.trustedHosts = Set(trustedHosts.compactMap(Self.normalizeHost))
    }

    private enum CodingKeys: String, CodingKey {
        case trustedBundleIDs
        case trustedHosts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawBundles = try container.decodeIfPresent(Set<String>.self, forKey: .trustedBundleIDs) ?? []
        let rawHosts = try container.decodeIfPresent(Set<String>.self, forKey: .trustedHosts) ?? []
        self.trustedBundleIDs = Set(rawBundles.compactMap(Self.normalizeBundleID))
        self.trustedHosts = Set(rawHosts.compactMap(Self.normalizeHost))
    }

    public var isEmpty: Bool {
        trustedBundleIDs.isEmpty && trustedHosts.isEmpty
    }

    /// Host-scoped when `pageHost` is present so trusting `mail.google.com` never blankets all of Chrome.
    /// Blocked system apps always return `false`.
    public func isTrusted(bundleID: String?, pageHost: String?) -> Bool {
        guard Self.mayTrustForeground(bundleID: bundleID, pageHost: pageHost) else {
            return false
        }
        if let normalizedHost = Self.normalizeHost(pageHost) {
            return trustedHosts.contains { Self.normalizeHost($0) == normalizedHost }
        }
        if let normalizedBundle = Self.normalizeBundleID(bundleID) {
            return trustedBundleIDs.contains { Self.normalizeBundleID($0) == normalizedBundle }
        }
        return false
    }

    /// Trusts `pageHost` when non-empty; otherwise trusts `bundleID`. Blocked apps are ignored.
    public mutating func trust(bundleID: String?, pageHost: String?) {
        guard Self.mayTrustForeground(bundleID: bundleID, pageHost: pageHost) else { return }
        if let normalizedHost = Self.normalizeHost(pageHost) {
            trustedHosts.insert(normalizedHost)
        } else if let normalizedBundle = Self.normalizeBundleID(bundleID) {
            trustedBundleIDs.insert(normalizedBundle)
        }
    }

    public mutating func revoke(bundleID: String) {
        guard let normalized = Self.normalizeBundleID(bundleID) else { return }
        trustedBundleIDs = Set(trustedBundleIDs.filter { Self.normalizeBundleID($0) != normalized })
    }

    public mutating func revoke(host: String) {
        guard let normalized = Self.normalizeHost(host) else { return }
        trustedHosts = Set(trustedHosts.filter { Self.normalizeHost($0) != normalized })
    }

    public mutating func clear() {
        trustedBundleIDs.removeAll()
        trustedHosts.removeAll()
    }

    // MARK: - Ironclad Safety Gates

    private static let nonTrustableReasonKeywords: [String] = [
        "send", "discard", "submit", "publish", "delete", "trash", "archive",
        "password", "payment", "card", "secret", "quit", "sign out", "log out",
        "erase", "format", "reset", "secure", "off limits", "not allowed",
        "activate another button", "line break",
    ]

    private static let nonTrustableLabelKeywords: [String] = [
        "pay", "payment", "purchase", "buy", "checkout", "card number", "cvv",
        "password", "passcode", "secret",
        "delete", "erase", "trash", "empty trash", "format", "reset",
        "submit", "post", "publish", "confirm",
        "quit", "sign out", "log out", "logout", "signout",
    ]

    /// True when the foreground target is a normal app/host that may be added to `DriveTrustPolicy`.
    /// Always `false` for blocked system apps (Terminal, Keychain Access, System Settings, etc.).
    public static func mayTrustForeground(bundleID: String?, pageHost: String?) -> Bool {
        if RiskGate.blockedAppReason(for: bundleID) != nil {
            return false
        }
        return normalizeHost(pageHost) != nil || normalizeBundleID(bundleID) != nil
    }

    /// Ironclad safety gate deciding whether a `RiskGate` verdict may be bypassed via per-app trust
    /// or offered an "Always for App" button.
    ///
    /// ALWAYS `false` for:
    /// - `.refuse` or `.allow`
    /// - blocked system apps (frontmost or `.openApp` target)
    /// - secure fields
    /// - any `SendGuard` / destructive / payment / credential / submit / quit reason or target label
    /// - destructive/quit key combos (`cmd+q`, `cmd+delete`)
    public static func mayTrust(verdict: RiskVerdict, action: AgentAction, context: RiskContext) -> Bool {
        guard case .ask(let reason) = verdict else {
            return false
        }
        if context.targetIsSecureField {
            return false
        }
        if RiskGate.blockedAppReason(for: context.frontBundleID, appName: context.frontAppName) != nil {
            return false
        }
        if case .openApp(let name) = action,
           RiskGate.isBlockedApp(name: name, bundleID: "") {
            return false
        }
        if case .key(let combo) = action {
            let key = KeyCombo(combo)
            if key.modifiers.contains("cmd") && (key.key == "q" || key.key == "delete") {
                return false
            }
        }
        switch action {
        case .type(let text, _), .typeRef(_, let text, _):
            if RiskGate.containsTabThenSubmit(text) || RiskGate.containsEmbeddedNewline(text) {
                return false
            }
        default:
            break
        }
        if containsSensitiveKeyword(reason, keywords: nonTrustableReasonKeywords) {
            return false
        }

        let labels = inspectedLabels(for: action, context: context)
        for label in labels {
            if !SendGuard.mayPress(label: label) {
                return false
            }
            if containsSensitiveKeyword(label, keywords: nonTrustableLabelKeywords) {
                return false
            }
        }

        return true
    }

    // MARK: - Helpers

    private static func inspectedLabels(for action: AgentAction, context: RiskContext) -> [String] {
        var labels = [context.targetLabel].compactMap { $0 }
        switch action {
        case .click(_, _, let label),
             .doubleClick(_, _, let label),
             .rightClick(_, _, let label),
             .clickRef(_, let label),
             .drag(_, _, _, _, let label),
             .hover(_, _, _, let label):
            labels.append(label)
        case .type(_, let into), .typeRef(_, _, let into):
            if let into { labels.append(into) }
        case .menu(let path):
            labels.append(RiskGate.menuLeaf(from: path))
        case .openURL(let url):
            let parts = URLComponents(string: url.contains("://") ? url : "https://" + url)
            labels.append((parts?.host ?? "") + " " + (parts?.path ?? ""))
        default:
            break
        }
        return labels
    }

    private static func containsSensitiveKeyword(_ text: String, keywords: [String]) -> Bool {
        let padded = " \(SendGuard.normalize(text)) "
        guard padded != "  " else { return false }
        let wholeWordOnly: Set<String> = ["quit", "post", "buy", "card", "reset", "pay"]
        return keywords.contains { keyword in
            if wholeWordOnly.contains(keyword) {
                return padded.contains(" \(keyword) ")
            }
            return padded.contains(" \(keyword)")
        }
    }

    private static func normalizeBundleID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizeHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if let parsed = RiskGate.host(of: trimmed), !parsed.isEmpty {
            return parsed
        }
        return trimmed.hasPrefix("www.") ? String(trimmed.dropFirst(4)) : trimmed
    }
}
