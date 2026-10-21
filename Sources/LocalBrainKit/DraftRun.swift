//
//  DraftRun.swift
//  LocalBrainKit
//
//  One "open an email draft" run, from the planned request to a final state. Every side effect
//  (the card, speech, the model call, opening the link) goes through DraftRunWorld, so the whole
//  flow is tested with a fake world, as MediaRunDriver is. The run writes the message first, then
//  opens the draft in the background, and never sends: a compose URL and a mailto link can only
//  open a draft, and the closing line always ends "it is not sent. press send yourself."
//
//  States, in order: understanding, finding (the address), writing, opening, ready. A request that
//  names no service stops at once and asks which. Reading the draft that is already open and
//  replying to a message need the page, which this version does not read, so they open a new draft
//  and the closing line says so.
//
//  Page text is never involved. The user's words go to the model, and only the model's text or the
//  user's own gist goes into the draft.
//

import Foundation

public enum DraftHandoff: Equatable, Sendable {
    /// No service was named.
    case needsService
    case cannotOpen(EmailService)
    case timeUp
}

/// What the run could not do and did a new draft instead.
public enum DraftDegradation: Equatable, Sendable {
    case openDraftUnreadable
    case replyUnsupported
}

public struct DraftReady: Equatable, Sendable {
    public let service: EmailService
    public let recipient: Recipient
    public let degradation: DraftDegradation?
}

public enum DraftRunState: Equatable, Sendable {
    case understanding, finding, writing, opening
    case ready(DraftReady)
    case handoff(DraftHandoff)
    case stopped

    /// A label with no payload, for the debug log (a ready state carries the address).
    public var logName: String {
        switch self {
        case .understanding: return "understanding"
        case .finding: return "finding"
        case .writing: return "writing"
        case .opening: return "opening"
        case .ready(let ready): return ready.degradation == nil ? "ready" : "ready-degraded"
        case .handoff(let reason):
            switch reason {
            case .needsService: return "handoff-needs-service"
            case .cannotOpen: return "handoff-cannot-open"
            case .timeUp: return "handoff-time-up"
            }
        case .stopped: return "stopped"
        }
    }

    public var isFinal: Bool {
        switch self {
        case .ready, .handoff, .stopped: return true
        case .understanding, .finding, .writing, .opening: return false
        }
    }
}

public enum DraftNarration {
    public static let notSent = "it is not sent. press send yourself."

    /// The card's heading: "Draft to Bob in Gmail".
    public static func cardTitle(for request: EmailDraftRequest) -> String {
        let service = request.service.map { $0.rawValue.capitalized }
        let place = service.map { " in \($0)" } ?? ""
        switch request.recipient {
        case .address(let address): return "Draft to \(address)\(place)"
        case .nameOnly(let name): return "Draft to \(name)\(place)"
        case .none: return "Draft\(place)"
        }
    }

    /// The short label of a step on the card. `done` lets the address step say what it heard.
    public static func stepTitle(for state: DraftRunState, request: EmailDraftRequest, done: Bool = false) -> String {
        switch state {
        case .understanding: return "Reading your request"
        case .finding:
            guard done else { return "Reading the address" }
            switch request.recipient {
            case .address(let address): return "Heard \(address)"
            case .nameOnly(let name): return "Heard the name \(name), no address"
            case .none: return "No recipient heard"
            }
        case .writing: return request.gist.isEmpty ? "No message to write" : "Writing the message"
        case .opening: return "Opening the draft in the background"
        case .ready: return "Ready"
        case .handoff, .stopped: return "Stopped"
        }
    }

    /// Which states are said aloud; the others only update the card. The writing line is skipped when
    /// there is no message to write.
    public static func isSpoken(_ state: DraftRunState, request: EmailDraftRequest) -> Bool {
        switch state {
        case .understanding, .finding: return false
        case .writing: return !request.gist.isEmpty
        case .opening, .ready, .handoff, .stopped: return true
        }
    }

    public static func line(for state: DraftRunState) -> String {
        switch state {
        case .understanding: return "reading your request."
        case .finding: return "reading the address."
        case .writing: return "writing the message."
        case .opening: return "opening the draft in the background."
        case .ready(let ready): return readyLine(ready)
        case .handoff(let reason):
            switch reason {
            case .needsService: return "i heard a draft, but not gmail or fastmail. say which one."
            case .cannotOpen(let service): return "i could not open \(service.rawValue), so no draft was made."
            case .timeUp: return "that took too long, so no draft was made."
            }
        case .stopped: return "okay, no draft."
        }
    }

    /// "the draft to bob@example.com is in gmail. it is not sent. press send yourself." With a name only,
    /// it says the To field is empty; with a degradation, it says what was done instead.
    static func readyLine(_ ready: DraftReady) -> String {
        let service = ready.service.rawValue
        let base: String
        switch ready.recipient {
        case .address(let address): base = "the draft to \(address) is in \(service)."
        case .nameOnly(let name): base = "the draft for \(name) is in \(service), but i have no address, so the to field is empty."
        case .none: base = "the draft is in \(service)."
        }
        let because: String
        switch ready.degradation {
        case .openDraftUnreadable?: because = "i can not read the open draft yet, so i opened a new one. "
        case .replyUnsupported?: because = "i can not find the message to reply to yet, so this is a new draft. "
        case nil: because = ""
        }
        return "\(because)\(base) \(DraftNarration.notSent)"
    }
}

public struct DraftCaps: Equatable, Sendable {
    /// The whole run. The message writer gets its own, longer window than a video run's 45 seconds.
    public var wallClockSeconds: Double
    public var writerSeconds: Double

    public init(wallClockSeconds: Double = 60, writerSeconds: Double = DraftWriter.defaultTimeoutSeconds) {
        self.wallClockSeconds = wallClockSeconds
        self.writerSeconds = writerSeconds
    }
}

/// The fields of the TEMP `draft` debug event. No address and no words of the message.
public struct DraftRunSummary: Equatable, Sendable {
    public let service: String?
    public let kind: String
    public let useOpenDraft: Bool
    public let recipientKind: String
    public let addressParsed: Bool
    public let gistChars: Int
    /// "model", "fallback", or "none" when there was no gist to write from.
    public let writer: String
    public let writerMs: Int
    public let bodyChars: Int
    public let opened: Bool
    public let fallbackReason: String?
    public let finalState: String

    public var logFields: [String: Any] {
        ["route": "draftEmail", "service": service ?? NSNull(), "kind": kind, "useOpenDraft": useOpenDraft,
         "recipientKind": recipientKind, "addressParsed": addressParsed, "gistChars": gistChars, "writer": writer,
         "writerMs": writerMs, "bodyChars": bodyChars, "opened": opened, "fallbackReason": fallbackReason ?? NSNull(),
         "finalState": finalState]
    }
}

@MainActor
public protocol DraftRunWorld: AnyObject {
    /// Shows (and speaks, or announces) the line for a state.
    func show(_ state: DraftRunState, line: String) async
    /// Speaks one extra line (the writer fallback notice).
    func say(_ line: String) async
    /// The model call, built by the app: the same gateway client chat uses, with the draft model.
    func makeGenerator() -> DraftWriter.Generate
    /// Opens the link in its app without bringing the app forward. False when it could not be opened.
    func open(_ opening: ComposeTarget.Opening) async -> Bool
    /// True once the user pressed Stop or a talk key.
    func isStopRequested() -> Bool
    /// Seconds on a monotonic clock.
    func now() -> Double
    /// Called once, at the final state.
    func finished(_ summary: DraftRunSummary)
}

@MainActor
public final class DraftRunDriver {
    private let request: EmailDraftRequest
    private let caps: DraftCaps
    private let gmailAccountIndex: Int
    private let world: DraftRunWorld

    public init(request: EmailDraftRequest, caps: DraftCaps = DraftCaps(),
                gmailAccountIndex: Int = ComposeTarget.defaultGmailAccountIndex, world: DraftRunWorld) {
        self.request = request
        self.caps = caps
        self.gmailAccountIndex = gmailAccountIndex
        self.world = world
    }

    private var writerName = "none"
    private var writerMs = 0
    private var bodyChars = 0
    private var fallbackReason: DraftFallbackReason?
    private var opened = false

    public func run() async -> DraftRunState {
        let startedAt = world.now()
        func timeIsUp() -> Bool { world.now() - startedAt > caps.wallClockSeconds }

        await show(.understanding)
        guard let service = request.service else { return await finish(.handoff(.needsService)) }
        if world.isStopRequested() { return await finish(.stopped) }

        await show(.finding)

        await show(.writing)
        var body = ""
        if !request.gist.isEmpty {
            let remaining = max(1, caps.wallClockSeconds - (world.now() - startedAt))
            let written = await DraftWriter.write(gist: request.gist, recipient: request.recipient,
                                                  timeoutSeconds: min(caps.writerSeconds, remaining),
                                                  generate: world.makeGenerator())
            body = written.text
            writerName = written.usedModel ? "model" : "fallback"
            writerMs = written.millis
            bodyChars = body.count
            fallbackReason = written.fallbackReason
            if world.isStopRequested() || written.fallbackReason == .cancelled { return await finish(.stopped) }
            if let reason = written.fallbackReason { await world.say(DraftWriter.spokenLine(for: reason)) }
        }
        if world.isStopRequested() { return await finish(.stopped) }
        if timeIsUp() { return await finish(.handoff(.timeUp)) }

        await show(.opening)
        var address = ""
        if case .address(let found) = request.recipient { address = found }
        let opening = ComposeTarget.opening(service: service, to: address, subject: request.subject ?? "", body: body,
                                            gmailAccountIndex: gmailAccountIndex)
        opened = await world.open(opening)
        guard opened else { return await finish(.handoff(.cannotOpen(service))) }

        let degradation: DraftDegradation? = request.useOpenDraft ? .openDraftUnreadable
            : (request.kind == .reply ? .replyUnsupported : nil)
        return await finish(.ready(DraftReady(service: service, recipient: request.recipient, degradation: degradation)))
    }

    private func show(_ state: DraftRunState) async {
        await world.show(state, line: DraftNarration.line(for: state))
    }

    private func finish(_ state: DraftRunState) async -> DraftRunState {
        await show(state)
        world.finished(DraftRunSummary(
            service: request.service?.rawValue, kind: request.kind.rawValue, useOpenDraft: request.useOpenDraft,
            recipientKind: request.recipient.kindName,
            addressParsed: { if case .address = request.recipient { return true } else { return false } }(),
            gistChars: request.gist.count, writer: writerName, writerMs: writerMs, bodyChars: bodyChars, opened: opened,
            fallbackReason: fallbackReason?.rawValue, finalState: state.logName))
        return state
    }
}
