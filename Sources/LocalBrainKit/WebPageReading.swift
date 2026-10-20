//
//  WebPageReading.swift
//  LocalBrainKit
//
//  The pure decisions of reading a web page through Accessibility (the AX
//  calls live in LocalClickyActions): which apps are Chromium browsers that
//  must be told an assistive client is reading, which page addresses count as
//  web pages, and how an element is named.
//

import Foundation

public enum WebPageReading {
    /// Longest label kept for one element.
    public static let maxLabelCharacters = 200
    /// Static text children joined to name a link that has no title.
    public static let maxLabelTextParts = 3

    private static let chromiumBundlePrefixes = [
        "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
    ]

    /// True for Chrome (with its Beta and Canary builds), Chromium, Brave and
    /// Edge: browsers that may not expose web content until asked to.
    public static func isChromiumBrowser(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return chromiumBundlePrefixes.contains { bundleIdentifier.hasPrefix($0) }
    }

    /// True for an http or https address, the only kind a page's web area has.
    public static func isWebURL(_ text: String?) -> Bool {
        guard let lowered = text?.lowercased() else { return false }
        return lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
    }

    /// The element's name: its title, else its description, else the first
    /// `maxLabelTextParts` non-blank `childTexts` joined by spaces. Trimmed and
    /// cut to `maxLabelCharacters`; empty when nothing names it. `childTexts`
    /// is only evaluated when the title and description are both blank.
    public static func label(title: String?, description: String?,
                             childTexts: @autoclosure () -> [String]) -> String {
        let named = [title, description].compactMap { trimmed($0) }.first
        let text = named ?? childTexts().compactMap { trimmed($0) }.prefix(maxLabelTextParts).joined(separator: " ")
        return String(text.prefix(maxLabelCharacters))
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text else { return nil }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}
