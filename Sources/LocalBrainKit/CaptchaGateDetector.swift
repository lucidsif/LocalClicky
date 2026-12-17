//
//  CaptchaGateDetector.swift
//  LocalBrainKit
//
//  Detects CAPTCHA and anti-bot human-verification gates in web search results
//  and live browser Accessibility observations. LocalClicky NEVER clicks, solves,
//  or bypasses CAPTCHAs — when a real site presents one during Drive, it immediately
//  hands off cleanly to the user (`ask_user`) so they can complete verification in
//  their browser and resume seamlessly.
//

import Foundation

public enum CaptchaGateDetector: Sendable {
    public static let userHandoffPrompt =
        "This site is showing a human verification check (CAPTCHA). Please complete it in your browser, then click Continue or say 'continue' and I'll pick up right where we left off."

    /// Strong phrases that unambiguously indicate an active bot-gate / CAPTCHA wall
    /// in fetched web markdown or browser Accessibility trees.
    private static let strongGatePhrases: [String] = [
        "unfortunately, bots use duckduckgo",
        "anomaly-modal",
        "please complete the following challenge",
        "verify you are human",
        "verify that you are human",
        "prove you are human",
        "confirm you are human",
        "are you a robot",
        "i'm not a robot",
        "im not a robot",
        "unusual traffic from your computer",
        "our systems have detected unusual traffic",
        "checking your browser before accessing",
        "attention required! | cloudflare",
        "cf-turnstile",
        "security check to access",
        "select all images with",
        "select all squares with",
        "complete the security check",
        "complete the captcha",
        "solve the captcha",
        "enter the characters you see",
        "type the characters you see",
    ]

    /// Widget/brand cues that indicate a live CAPTCHA when paired with challenge/verification
    /// context (or inside a short AX tree / bot page).
    private static let widgetCues: [String] = [
        "recaptcha",
        "hcaptcha",
        "turnstile",
        "arkose",
        "perimeterx",
        "datadome",
    ]

    /// Returns `true` when fetched web search/page markdown is a bot-gate or CAPTCHA wall
    /// rather than real content.
    public static func isBotGateWebContent(_ markdown: String) -> Bool {
        let lowered = markdown.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return false }

        if strongGatePhrases.contains(where: lowered.contains) {
            return true
        }
        // Short pages (< 1800 chars) mentioning a CAPTCHA widget or Cloudflare "just a moment"
        // challenge are almost always interstitial walls rather than articles discussing CAPTCHAs.
        if lowered.count < 1800 {
            if lowered.contains("just a moment...") && lowered.contains("cloudflare") {
                return true
            }
            if widgetCues.contains(where: lowered.contains)
                && (lowered.contains("verify") || lowered.contains("challenge") || lowered.contains("robot") || lowered.contains("human")) {
                return true
            }
        }
        return false
    }

    /// Inspects a live Drive Accessibility observation and returns the user handoff prompt
    /// if the active browser page is gated by a CAPTCHA / human verification challenge.
    public static func detectInObservation(
        accessibilitySummary: String,
        pageHost: String?
    ) -> String? {
        let lowered = accessibilitySummary.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return nil }

        // Only trigger on actual browser pages or when strong interactive CAPTCHA text is visible.
        if strongGatePhrases.contains(where: lowered.contains) {
            return userHandoffPrompt
        }

        let isBrowserPage = (pageHost?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        if isBrowserPage {
            let hasWidgetCue = widgetCues.contains(where: lowered.contains)
            let hasChallengeContext = lowered.contains("verify")
                || lowered.contains("challenge")
                || lowered.contains("checkbox")
                || lowered.contains("robot")
                || lowered.contains("human")
            if hasWidgetCue && hasChallengeContext {
                return userHandoffPrompt
            }
        }
        return nil
    }
}
