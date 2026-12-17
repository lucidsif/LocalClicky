//
//  ComputerUseRouting.swift
//  LocalBrainKit
//
//  Pure intent classifier for routing explicit or multi-step voice requests on
//  push-to-talk directly into the unified Computer Use / Drive runner across
//  Studio Broker, T3 Pi, and text-only T3 Maple.
//
//  Deliberately conservative: never steals ordinary questions, pointing/single
//  click turns, sketches/stages, single-shot app launches ("open spotify"),
//  plain browser navigation ("open gmail", "open a new tab and go to gmail",
//  "go to my gmail and open up a draft"), drafts, Bear notes, or playMedia.
//

import Foundation

public enum ComputerUseIntent {
    private static let leadIns = [
        "hey clicky, ", "hey clicky ", "clicky, ", "clicky ",
        "can you please ", "could you please ", "would you please ",
        "can you help me ", "could you help me ", "would you help me ",
        "can you ", "could you ", "would you ",
        "go and help me ", "go help me ", "help me go ", "help me ",
        "i want you to ", "i'd like you to ", "i would like you to ",
        "please ",
        "i'm on this page, ", "i'm on this page ",
        "i'm on a page, ", "i'm on a page ",
        "i am on this page, ", "i am on this page ",
        "on this page, ", "on this page ",
        "on the page, ", "on the page ",
        "on this website, ", "on this website ",
        "on this site, ", "on this site ",
        "at this website, ", "at this website ",
        "at this site, ", "at this site ",
        "here, ",
        "hey, ", "hey ",
        "okay, ", "okay ",
        "ok, ", "ok ",
        "so, ", "so ",
        "now, ", "now ",
        "just ",
    ]

    /// Natural action phrases that work either bare ("do this for me") or followed
    /// by punctuation/space + task ("do this for me: fill out the form").
    private static let bareOrPrefixedActionPhrases = [
        "do this for me",
        "do that for me",
        "do it for me",
        "handle this for me",
        "handle that for me",
    ]

    private static let explicitPrefixes = [
        "use my computer to ",
        "use the computer to ",
        "use my mac to ",
        "use the mac to ",
        "computer use: ",
        "computer use, ",
        "computer use ",
        "automate ",
        "on my computer, ",
        "on my mac, ",
        "drive: ",
        "drive, ",
        "drive ",
        "do this:",
        "do this,",
        "do that:",
        "do that,",
        "go do ",
        "take care of ",
        "fill out ",
        "fill in ",
        "sign in to ",
        "log in to ",
        "login to ",
    ]

    /// Verb + required preposition pairs for natural single-clause Computer Use
    /// actions (e.g. "type hello into the search box", "download the invoice from
    /// stripe", "upload the resume to linkedin") without catching unrelated idioms
    /// like "type it out" (.showText).
    private static let pairedPrepositionTriggers: [(verbPrefix: String, prepositions: [String])] = [
        ("type ", [" into ", " in the "]),
        ("download ", [" from "]),
        ("upload ", [" to "]),
    ]

    private static let questionOrVisualPrefixes = [
        "what ", "what's ", "whats ", "who ", "who's ", "whos ",
        "when ", "why ", "where ", "which ", "how ",
        "explain ", "describe ", "define ", "tell me ",
        "point ", "show me ", "draw ", "sketch ", "diagram ",
        "illustrate ", "simulate ", "animate ", "circle ",
        "highlight ", "underline ", "is ", "are ", "does ", "do ",
    ]

    private static let selfDirectedQuestionPrefixes = [
        "should i ", "can i ", "could i ", "would i ", "am i ", "will i ",
    ]

    private static let scrollOrNavStarters = [
        "scroll ", "go to ", "goto ", "navigate ", "head ", "jump ",
    ]

    private static let pointingCues = [
        "where do i", "where is the", "where's the", "show me where",
        "point at", "point to",
    ]

    private static let launchOrNavPrefixes = [
        "open up ", "open ", "launch ", "go to ", "goto ",
        "navigate to ", "switch to ", "pull up ", "bring up ", "head to ",
    ]

    private static let compoundConnectors = [
        " and then ", ", then ", " then ", ", and ", " and ",
    ]

    private static let bareDraftClauses: Set<String> = [
        "open up a draft", "open a draft", "start a draft",
        "open draft", "new draft", "open up draft",
    ]

    private static let followUpVerbPrefixes = [
        "click ", "press ", "tap ",
        "type ", "enter ",
        "fill ", "search ", "submit ",
        "scroll ", "select ", "choose ", "check ", "uncheck ", "toggle ",
        "compose ", "send ",
        "create ", "add ",
        "navigate ", "download ", "upload ", "export ", "save ",
        "reply ", "star ", "close ",
        "switch to ", "go to ", "open ",
    ]

    private static let exactFollowUpVerbs: Set<String> = [
        "click", "submit", "scroll", "compose", "download", "save", "reply",
    ]

    /// True when the spoken transcript explicitly asks for Computer Use or describes
    /// a multi-step interactive workflow across an app or browser.
    public static func wantsComputerUse(_ transcript: String) -> Bool {
        let text = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        // Never hijack pointing questions.
        if pointingCues.contains(where: text.contains) { return false }

        let stripped = stripLeadIns(from: text)

        // 1) Explicit Computer Use / Drive trigger phrases & prefixes
        //    (checked before questionOrVisualPrefixes so "do this for me" /
        //    "do this: ..." match cleanly while "do you know ..." falls through).
        let trimmedStripped = stripped.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        for phrase in bareOrPrefixedActionPhrases {
            if trimmedStripped == phrase
                || stripped.hasPrefix("\(phrase) ")
                || stripped.hasPrefix("\(phrase):")
                || stripped.hasPrefix("\(phrase),") {
                return true
            }
        }

        for prefix in explicitPrefixes where stripped.hasPrefix(prefix) {
            let remainder = String(stripped.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
            if !remainder.isEmpty {
                return true
            }
        }

        // "go ahead and ..." triggers Computer Use except for bare single-shot
        // clicks handled by wantsClick ("go ahead and click the save button")
        // or question/visual requests ("go ahead and sketch a 3D car").
        if stripped.hasPrefix("go ahead and ") {
            let remainder = String(stripped.dropFirst("go ahead and ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedRemainder = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
            if !cleanedRemainder.isEmpty {
                let isSingleShotClick = (
                    cleanedRemainder == "click"
                        || cleanedRemainder.hasPrefix("click ")
                        || cleanedRemainder.hasPrefix("double click")
                        || cleanedRemainder.hasPrefix("double-click")
                        || ConversationRouter.wantsClick(text)
                ) && splitFirstCompound(remainder) == nil
                let isQuestionOrVisual = questionOrVisualPrefixes.contains { prefix in
                    prefix != "do " && cleanedRemainder.hasPrefix(prefix)
                }
                if !isSingleShotClick && !isQuestionOrVisual {
                    return true
                }
            }
        }

        // Paired verb + preposition triggers ("type X into Y", "download X from Y", "upload X to Y").
        for trigger in pairedPrepositionTriggers where stripped.hasPrefix(trigger.verbPrefix) {
            let afterVerb = String(stripped.dropFirst(trigger.verbPrefix.count))
            for prep in trigger.prepositions {
                if let range = afterVerb.range(of: prep) {
                    let lhs = String(afterVerb[..<range.lowerBound])
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
                    let rhs = String(afterVerb[range.upperBound...])
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
                    if !lhs.isEmpty && !rhs.isEmpty {
                        return true
                    }
                }
            }
        }

        // 2) Reject ordinary questions, explanations, and single-shot visual requests.
        if questionOrVisualPrefixes.contains(where: text.hasPrefix) { return false }
        if questionOrVisualPrefixes.contains(where: stripped.hasPrefix) { return false }
        if selfDirectedQuestionPrefixes.contains(where: stripped.hasPrefix) { return false }

        // 2b) Imperative form-filling clauses anywhere in a non-question command
        //     (e.g. "complete the contact form at the bottom", "scroll down and fill
        //     out the contact form at the bottom", "go to the bottom of the page
        //     and fill out the form", "submit the contact form").
        if containsFormFillingImperativeClause(stripped) { return true }

        // 2c) Off-screen online portal / registration / application / filing workflows
        //     (e.g. "hey, go help me register online for a property in New York City with the HPD",
        //     "apply online for a passport renewal", "file my annual registration online").
        if containsOnlinePortalWorkflowClause(stripped) { return true }

        // 3) Multi-step compound browser/app chains with an interactive follow-up verb.
        guard launchOrNavPrefixes.contains(where: stripped.hasPrefix) else { return false }
        guard let (firstClause, rest) = splitFirstCompound(stripped) else { return false }
        guard targetsAppOrWeb(firstClause) else { return false }

        // Preserve existing deterministic single-shot browser idioms.
        let cleanedRest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        if bareDraftClauses.contains(cleanedRest) { return false }
        if isNewTabPhrase(firstClause) && isSimpleSiteOrDraftChain(cleanedRest) {
            return false
        }

        return hasInteractiveFollowUp(cleanedRest)
    }

    // MARK: - Helpers

    private static func stripLeadIns(from text: String) -> String {
        var result = text
        for _ in 0..<3 {
            var matched = false
            for leadIn in leadIns where result.hasPrefix(leadIn) {
                result = String(result.dropFirst(leadIn.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                matched = true
                break
            }
            if !matched { break }
        }
        return result
    }

    private static let onlineWorkflowVerbs: [String] = [
        "register ", "apply ", "renew ", "file ", "sign up ", "signup ",
        "enroll ", "enrol ", "book ", "schedule ", "check in ",
    ]

    private static let onlinePortalCues: [String] = [
        " online", " on the website", " on the web", " on their website",
        " portal", " website", " registration", " application",
    ]

    /// True when a non-question imperative asks LocalClicky to help complete an online
    /// registration, application, renewal, filing, or booking workflow (even when the
    /// relevant website is not open on screen yet).
    private static func containsOnlinePortalWorkflowClause(_ stripped: String) -> Bool {
        let normalized = stripped.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
        guard !normalized.isEmpty else { return false }

        // Never steal pure web-lookup or informational questions.
        if normalized.hasSuffix("?") { return false }

        let startsWithWorkflowVerb = onlineWorkflowVerbs.contains { normalized.hasPrefix($0) }
        guard startsWithWorkflowVerb else { return false }

        return onlinePortalCues.contains { normalized.contains($0) }
    }

    private static func containsFormFillingImperativeClause(_ stripped: String) -> Bool {
        let mentionsForm = stripped.range(of: #"\bforms?\b"#, options: .regularExpression) != nil
        var remaining = stripped
        while !remaining.isEmpty {
            let clause: String
            if let (head, tail) = splitFirstCompound(remaining) {
                clause = head
                remaining = tail
            } else if let commaRange = remaining.range(of: ", ") {
                clause = String(remaining[..<commaRange.lowerBound])
                remaining = String(remaining[commaRange.upperBound...])
            } else {
                clause = remaining
                remaining = ""
            }
            if isFormFillingClause(clause, fullTextMentionsForm: mentionsForm) {
                return true
            }
        }

        if scrollOrNavStarters.contains(where: stripped.hasPrefix) {
            var searchStart = stripped.startIndex
            while let toRange = stripped.range(of: " to ", range: searchStart..<stripped.endIndex) {
                let tail = String(stripped[toRange.upperBound...])
                if isFormFillingClause(tail, fullTextMentionsForm: mentionsForm) {
                    return true
                }
                searchStart = toRange.upperBound
            }
        }

        return false
    }

    private static func isFormFillingClause(_ clause: String, fullTextMentionsForm: Bool = false) -> Bool {
        let trimmed = clause.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
        guard !trimmed.isEmpty else { return false }
        for prefix in ["fill out ", "fill in "] where trimmed.hasPrefix(prefix) {
            let remainder = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return !remainder.isEmpty
        }
        if fullTextMentionsForm && (trimmed == "fill it out" || trimmed == "fill it in" || trimmed.hasPrefix("fill it out ") || trimmed.hasPrefix("fill it in ")) {
            return true
        }
        let formVerbs = ["fill ", "complete ", "submit "]
        if formVerbs.contains(where: trimmed.hasPrefix) {
            return trimmed.range(of: #"\bforms?\b"#, options: .regularExpression) != nil
        }
        return false
    }

    private static func splitFirstCompound(_ text: String) -> (String, String)? {
        var bestRange: Range<String.Index>?
        for connector in compoundConnectors {
            if let range = text.range(of: connector) {
                if bestRange == nil || range.lowerBound < bestRange!.lowerBound {
                    bestRange = range
                }
            }
        }
        guard let range = bestRange else { return nil }
        let first = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !rest.isEmpty else { return nil }
        return (first, rest)
    }

    private static func targetsAppOrWeb(_ clause: String) -> Bool {
        if AppCommandPlanner.isAppLaunch(clause) { return true }
        if ConversationRouter.hasWebTarget(clause) { return true }
        let padded = " \(clause) "
        for appName in AppCommandPlanner.knownAppNames where padded.contains(" \(appName) ") {
            return true
        }
        return false
    }

    private static func isNewTabPhrase(_ clause: String) -> Bool {
        clause.contains("new tab") || clause.contains("a tab") || clause.contains("another tab")
    }

    private static func isSimpleSiteOrDraftChain(_ rest: String) -> Bool {
        // e.g. "go to gmail" or "go to my gmail, and open up a draft"
        if let (subFirst, subRest) = splitFirstCompound(rest) {
            return isBareSiteOpen(subFirst) && (bareDraftClauses.contains(subRest) || isBareSiteOpen(subRest))
        }
        return isBareSiteOpen(rest) || bareDraftClauses.contains(rest)
    }

    private static func isBareSiteOpen(_ clause: String) -> Bool {
        let trimmed = clause.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        let prefixes = ["go to ", "goto ", "open up ", "open ", "visit ", "navigate to "]
        guard let prefix = prefixes.first(where: trimmed.hasPrefix) else { return false }
        var target = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        for article in ["my ", "the "] where target.hasPrefix(article) {
            target = String(target.dropFirst(article.count))
        }
        if target.hasSuffix(" in the browser") {
            target = String(target.dropLast(" in the browser".count)).trimmingCharacters(in: .whitespaces)
        }
        return ConversationRouter.knownSites.contains(target) || target.contains(".")
    }

    private static func hasInteractiveFollowUp(_ rest: String) -> Bool {
        // Check the first follow-up clause and any further chained clauses.
        var remaining = rest
        while !remaining.isEmpty {
            let clause: String
            if let (head, tail) = splitFirstCompound(remaining) {
                clause = head
                remaining = tail
            } else {
                clause = remaining
                remaining = ""
            }
            if clauseMatchesInteractiveVerb(clause) {
                return true
            }
        }
        return false
    }

    private static func clauseMatchesInteractiveVerb(_ clause: String) -> Bool {
        let trimmed = clause.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        guard !trimmed.isEmpty else { return false }
        if exactFollowUpVerbs.contains(trimmed) { return true }
        if bareDraftClauses.contains(trimmed) { return false }
        for prefix in followUpVerbPrefixes where trimmed.hasPrefix(prefix) {
            if (prefix == "open " || prefix == "go to ") && isBareSiteOpen(trimmed) {
                continue
            }
            return true
        }
        return false
    }
}
