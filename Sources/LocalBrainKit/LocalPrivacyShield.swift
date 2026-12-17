//
//  LocalPrivacyShield.swift
//  LocalBrainKit
//
//  On-device Privacy Shield protecting sensitive apps (password managers & vaults)
//  and auto-redacting secrets (API keys, Bearer tokens, JWTs, PEM private keys,
//  SSNs, and Luhn-validated credit cards) before AX, OCR, or web page text ever
//  enters a prompt, log, or chat history across 100% Local, 100% Maple, and Hybrid.
//

import Foundation

public enum LocalPrivacyShield: Sendable {
    public static let redactionPlaceholder = "[REDACTED_SECRET]"

    /// Built-in password manager and credential vault bundle ID prefixes excluded from
    /// ScreenCaptureKit capture, Accessibility walks, and OCR.
    public static let excludedBundleIDPrefixes: [String] = [
        "com.1password.",
        "com.agilebits.onepassword",
        "com.bitwarden.",
        "com.apple.Passwords",
        "org.keepassxc.keepassxc",
        "com.dashlane.",
        "com.lastpass.",
        "com.nordpass.",
        "com.enpass.",
        "com.keepersecurity.",
        "com.apple.keychainaccess",
    ]

    /// Built-in password manager / vault app display names (lowercased).
    public static let excludedAppNames: Set<String> = [
        "1password",
        "1password 7",
        "1password 8",
        "bitwarden",
        "passwords",
        "keepassxc",
        "dashlane",
        "lastpass",
        "nordpass",
        "enpass",
        "keeper password manager",
        "keychain access",
    ]

    /// Returns `true` when an application should be excluded from screen capture, AX, and OCR.
    public static func isPrivacyExcludedApp(
        bundleID: String?,
        appName: String?,
        customExcludedBundleIDs: Set<String> = []
    ) -> Bool {
        let normalizedBundle = (bundleID ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedName = (appName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if !normalizedBundle.isEmpty {
            if customExcludedBundleIDs.contains(where: { $0.lowercased() == normalizedBundle }) {
                return true
            }
            if excludedBundleIDPrefixes.contains(where: { normalizedBundle.hasPrefix($0.lowercased()) }) {
                return true
            }
        }
        if !normalizedName.isEmpty && excludedAppNames.contains(normalizedName) {
            return true
        }
        return false
    }

    public struct RedactionResult: Equatable, Sendable {
        public let text: String
        public let redactedCount: Int
        public var didRedact: Bool { redactedCount > 0 }

        public init(text: String, redactedCount: Int) {
            self.text = text
            self.redactedCount = redactedCount
        }
    }

    private static let secretPatterns: [NSRegularExpression] = {
        let rawPatterns: [String] = [
            // PEM private key blocks (multiline)
            #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            // JWTs (three base64url segments starting with eyJ)
            #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            // OpenAI / Anthropic / Stripe / common sk- keys
            #"\bsk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{20,}\b"#,
            // GitHub personal/OAuth/fine-grained tokens
            #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b"#,
            #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
            // AWS Access Key IDs
            #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
            // Slack tokens
            #"\bxox[baprs]-[A-Za-z0-9-]{16,}\b"#,
            // Google API keys
            #"\bAIza[0-9A-Za-z_-]{35}\b"#,
            // Bearer authorization tokens
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{20,}\b"#,
            // US SSNs (dashed format to avoid matching ordinary phone/order numbers)
            #"\b(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b"#,
        ]
        return rawPatterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    private static let cardCandidateRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:\d[ -]?){13,19}\b"#,
        options: []
    )

    /// Redacts API keys, JWTs, PEM blocks, Bearer tokens, SSNs, and Luhn-valid credit cards.
    public static func redactSecretsWithReport(in input: String) -> RedactionResult {
        guard !input.isEmpty else { return RedactionResult(text: input, redactedCount: 0) }
        var working = input
        var totalRedactions = 0

        for regex in secretPatterns {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            let matches = regex.matches(in: working, options: [], range: range)
            guard !matches.isEmpty else { continue }
            totalRedactions += matches.count
            working = regex.stringByReplacingMatches(
                in: working,
                options: [],
                range: range,
                withTemplate: redactionPlaceholder
            )
        }

        // Luhn-validated credit card numbers (13–19 digits with optional spaces/dashes)
        if let cardRegex = cardCandidateRegex {
            let ns = working as NSString
            let matches = cardRegex.matches(
                in: working,
                options: [],
                range: NSRange(location: 0, length: ns.length)
            )
            if !matches.isEmpty {
                var mutable = working
                for match in matches.reversed() {
                    guard let swiftRange = Range(match.range, in: mutable) else { continue }
                    let candidate = String(mutable[swiftRange])
                    let digits = candidate.filter(\.isNumber)
                    if (13...19).contains(digits.count) && passesLuhnCheck(digits) {
                        mutable.replaceSubrange(swiftRange, with: redactionPlaceholder)
                        totalRedactions += 1
                    }
                }
                working = mutable
            }
        }

        return RedactionResult(text: working, redactedCount: totalRedactions)
    }

    public static func redactSecrets(in input: String) -> String {
        redactSecretsWithReport(in: input).text
    }

    /// Standard Luhn check to avoid false-positive redactions on random 13–19 digit IDs.
    public static func passesLuhnCheck(_ digits: String) -> Bool {
        let nums = digits.compactMap { $0.wholeNumberValue }
        guard nums.count == digits.count, (13...19).contains(nums.count) else { return false }
        // Reject all-identical digits (e.g. 0000000000000000)
        if Set(nums).count == 1 { return false }
        var sum = 0
        var shouldDouble = false
        for digit in nums.reversed() {
            var val = digit
            if shouldDouble {
                val *= 2
                if val > 9 { val -= 9 }
            }
            sum += val
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }
}
