//
//  DraftPrompts.swift
//  LocalBrainKit
//
//  The prompt that turns the gist of a spoken email request into a short plain email body. It lives
//  here, not in LocalPrompts.swift, because the evals pin that file by hash. The model sees the
//  recipient's name when one was heard and the gist; never an address, never the screen.
//

import Foundation

public enum DraftPrompts {
    /// The most words the email may have; the prompt asks, the writer does not enforce it.
    public static let maxWords = 120

    public static let system = """
    you write a short plain email for the user, whose name is Tawsif. you are given the gist of what he wants to say and, sometimes, the name of the person it is for.

    rules:
    - write only the body of the email, as Tawsif, in the first person.
    - start with a short greeting using the name you were given. with no name, start with "Hi,".
    - use only what the gist says. do not invent facts, names, dates, numbers or promises.
    - no subject line. do not add a sign-off name; end with the last sentence.
    - at most \(maxWords) words. plain text only: no markdown, no quotes around the email, no notes to the user.
    - never mention that you are an AI or that this is a draft.
    """

    /// The user turn: the name (if any) and the gist, each on its own line.
    public static func user(recipient: Recipient, gist: String) -> String {
        var lines: [String] = []
        if case .nameOnly(let name) = recipient { lines.append("recipient name: \(name)") }
        lines.append("gist: \(gist)")
        return lines.joined(separator: "\n")
    }
}
