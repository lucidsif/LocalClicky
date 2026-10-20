//
//  AgentTaskPlanner.swift
//  LocalBrainKit
//
//  Detects the one multi-step computer task LocalClicky can run on its own:
//  "go to youtube and play <video>". Pure and deterministic, no model: a play verb
//  plus the word "youtube" is the whole trigger, so "play X on spotify", "open
//  youtube" and "search youtube for X" (a plain browser search) never match.
//

import Foundation

/// What to play and where to look for it.
public struct MediaRequest: Equatable, Sendable {
    /// The words naming the video, e.g. "lucid dreams by juice wrld".
    public let query: String
    public let searchURL: String
    /// The run stops if the page leaves this domain.
    public let domainLock: String

    public init(query: String, searchURL: String, domainLock: String) {
        self.query = query
        self.searchURL = searchURL
        self.domainLock = domainLock
    }
}

public enum MediaIntent: Equatable, Sendable {
    case play(MediaRequest)
    /// A play request with no usable video name ("open youtube and play a video"):
    /// the app asks which video.
    case needsQuery
}

public enum AgentTaskPlanner {

    public static func mediaIntent(from transcript: String) -> MediaIntent? {
        let text = ComputerActionPlanner.normalize(transcript).replacingOccurrences(of: "you tube", with: "youtube")
        // Punctuation becomes a space; apostrophes stay so "don't stop me now" survives.
        let words = text
            .map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ")
            .map(String.init)
        guard words.contains("youtube"), let (verb, afterVerb) = wordsAfterPlayVerb(in: words) else { return nil }

        var query = removingSite(from: afterVerb)
        stripFiller(&query)
        let joined = query.joined(separator: " ")
        guard !joined.isEmpty, !genericQueries.contains(joined) else {
            // "watch" is also ordinary talk ("i watch youtube a lot"), so without a
            // video name it is not a request; the play verbs still ask which video.
            return verb == ["watch"] ? nil : .needsQuery
        }
        return .play(MediaRequest(query: joined,
                                  searchURL: BrowserCommandPlanner.youtubeSearchURL(query: joined),
                                  domainLock: "youtube.com"))
    }

    private static let playVerbs: [[String]] = [["start", "playing"], ["put", "on"], ["play"], ["watch"]]

    private static let genericQueries: Set<String> = [
        "a video", "video", "videos", "something", "anything", "a song", "song", "music", "some music",
        // What is left of "a video" or "some video" once the trailing "video" is stripped.
        "a", "an", "some", "the",
    ]

    /// "i watch youtube a lot" is talk about habits, not a request. "you" is left out on
    /// purpose: "can you play X on youtube" is a request.
    private static let subjectPronouns: Set<String> = ["i", "we", "they", "he", "she"]

    /// The first play verb and the words after it, nil when there is none. A verb right
    /// after a subject pronoun is skipped.
    private static func wordsAfterPlayVerb(in words: [String]) -> (verb: [String], rest: [String])? {
        for start in words.indices where start == 0 || !subjectPronouns.contains(words[start - 1]) {
            for verb in playVerbs where words[start...].starts(with: verb) {
                return (verb, Array(words[(start + verb.count)...]))
            }
        }
        return nil
    }

    /// Drops "youtube" and the preposition just before it ("on youtube").
    private static func removingSite(from words: [String]) -> [String] {
        let prepositions: Set<String> = ["on", "in", "from", "at", "using", "via", "with"]
        var kept: [String] = []
        for word in words {
            if word == "youtube" {
                if let last = kept.last, prepositions.contains(last) { kept.removeLast() }
                continue
            }
            kept.append(word)
        }
        return kept
    }

    private static let leadingFiller: [[String]] = [
        ["the", "music", "video", "for"], ["a", "video", "called"], ["a", "video", "of"],
        ["the", "video"], ["the", "song"], ["me"],
    ]
    private static let trailingFiller: [[String]] = [["for", "me"], ["please"], ["video"]]

    private static func stripFiller(_ words: inout [String]) {
        var changed = true
        while changed {
            changed = false
            for phrase in leadingFiller where words.starts(with: phrase) {
                words.removeFirst(phrase.count)
                changed = true
            }
            for phrase in trailingFiller where words.count >= phrase.count && Array(words.suffix(phrase.count)) == phrase {
                words.removeLast(phrase.count)
                changed = true
            }
        }
    }
}
