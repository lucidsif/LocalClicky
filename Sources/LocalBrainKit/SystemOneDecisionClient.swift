//
//  SystemOneDecisionClient.swift
//  LocalBrainKit
//
//  Pure-Swift loopback-only System-1 fast decision client.
//  Routes bounded UI choice steps either to the local VLX-Decide / System-1
//  sidecar (`http://127.0.0.1:8311/v1/systemone`) or to pinned Studio Broker
//  1-token oMLX logprobs (`http://127.0.0.1:8895/v1/chat/completions`).
//  No AppKit, no cloud calls.
//

import CoreGraphics
import Foundation

/// Execution backend mode for System-1 fast UI choice selection.
public enum SystemOneBackendMode: String, CaseIterable, Codable, Sendable {
    case auto
    case sidecarOnly
    case omlxLogprobs
    case off
}

/// Which local inference source produced a `SystemOneChoiceResult`.
public enum SystemOneChoiceSource: String, Equatable, Sendable {
    case sidecar
    case omlxLogprobs
}

/// One indexed candidate UI element passed to System-1 fast choice selection.
public struct SystemOneCandidate: Equatable, Sendable {
    public let ref: String
    public let role: String
    public let label: String
    public let normalizedBBox: [Int]?

    public init(
        ref: String,
        role: String,
        label: String,
        normalizedBBox: [Int]? = nil
    ) {
        self.ref = ref
        self.role = role
        self.label = label
        self.normalizedBBox = normalizedBBox
    }
}

/// Input payload for one bounded System-1 UI choice step.
public struct SystemOneRequest: Equatable, Sendable {
    public let task: String
    public let frontAppName: String
    public let state: String
    public let candidates: [SystemOneCandidate]
    public let options: [String]
    public let timeoutSeconds: Double

    public init(
        task: String,
        frontAppName: String,
        state: String,
        candidates: [SystemOneCandidate],
        options: [String],
        timeoutSeconds: Double = 0.35
    ) {
        self.task = task
        self.frontAppName = frontAppName
        self.state = state
        self.candidates = candidates
        self.options = options
        self.timeoutSeconds = timeoutSeconds
    }
}

/// Scored choice returned by System-1 fast decision inference.
public struct SystemOneChoiceResult: Equatable, Sendable {
    public let choice: String
    public let confidence: Double
    public let margin: Double
    public let latencyMs: Double
    public let source: SystemOneChoiceSource
    public let matchedCandidate: SystemOneCandidate?

    public init(
        choice: String,
        confidence: Double,
        margin: Double,
        latencyMs: Double,
        source: SystemOneChoiceSource,
        matchedCandidate: SystemOneCandidate? = nil
    ) {
        self.choice = choice
        self.confidence = confidence
        self.margin = margin
        self.latencyMs = latencyMs
        self.source = source
        self.matchedCandidate = matchedCandidate
    }
}

/// Thread-safe short-lived negative health cache so an offline sidecar incurs
/// zero network overhead on subsequent turns in `.auto` mode.
private final class NegativeSidecarHealthCache: @unchecked Sendable {
    private let lock = NSLock()
    private let ttlSeconds: TimeInterval
    private var offlineUntilByEndpoint: [String: Date] = [:]

    init(ttlSeconds: TimeInterval = 15.0) {
        self.ttlSeconds = ttlSeconds
    }

    func isMarkedOffline(for url: URL, now: Date = Date()) -> Bool {
        let key = url.absoluteString
        lock.lock()
        defer { lock.unlock() }
        guard let until = offlineUntilByEndpoint[key] else {
            return false
        }
        if now < until {
            return true
        }
        offlineUntilByEndpoint.removeValue(forKey: key)
        return false
    }

    func markOffline(for url: URL, now: Date = Date()) {
        let key = url.absoluteString
        lock.lock()
        offlineUntilByEndpoint[key] = now.addingTimeInterval(ttlSeconds)
        lock.unlock()
    }

    func clearOffline(for url: URL) {
        let key = url.absoluteString
        lock.lock()
        offlineUntilByEndpoint.removeValue(forKey: key)
        lock.unlock()
    }
}

/// Loopback-only client for System-1 fast UI choice selection via a local
/// `/v1/systemone` sidecar or pinned Studio Broker oMLX 1-token logprobs.
public final class SystemOneDecisionClient: @unchecked Sendable {
    public static let defaultSidecarURL = URL(string: "http://127.0.0.1:8311")!
    public static let defaultPinnedOMLXModel = "gemma-4-e4b-it-OptiQ-4bit"
    public static let maxResponseBytes = 1 * 1024 * 1024
    public static let escalateLetter = "0"

    /// 52 single-character option IDs (`A`..`Z`, `a`..`z`), leaving `"0"` for `__escalate__`.
    public static let optionLetters: [String] = {
        let upper = (UnicodeScalar("A").value...UnicodeScalar("Z").value)
            .compactMap { UnicodeScalar($0).map { String($0) } }
        let lower = (UnicodeScalar("a").value...UnicodeScalar("z").value)
            .compactMap { UnicodeScalar($0).map { String($0) } }
        return upper + lower
    }()

    public let mode: SystemOneBackendMode
    public let sidecarURL: URL
    public let omlxBaseURL: URL
    public let omlxModelId: String
    public let omlxApiKey: String

    private let session: URLSession
    private let negativeHealthCache = NegativeSidecarHealthCache(ttlSeconds: 15.0)

    public init(
        mode: SystemOneBackendMode = .auto,
        sidecarURL: URL = SystemOneDecisionClient.defaultSidecarURL,
        omlxBaseURL: URL = OpenAICompatClient.defaultBaseURL,
        omlxModelId: String = SystemOneDecisionClient.defaultPinnedOMLXModel,
        omlxApiKey: String = "local",
        session: URLSession? = nil
    ) {
        self.mode = mode
        self.sidecarURL = sidecarURL
        self.omlxBaseURL = omlxBaseURL
        self.omlxModelId = omlxModelId
        self.omlxApiKey = omlxApiKey

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 5
            config.timeoutIntervalForResource = 10
            config.waitsForConnectivity = false
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            self.session = URLSession(
                configuration: config,
                delegate: NoRedirectDelegate(),
                delegateQueue: nil
            )
        }
    }

    // MARK: - Loopback Validation & URL Helpers

    /// True only when `url` targets a loopback host (`127.0.0.1`, `localhost`, or `::1`)
    /// over `http`/`https` and does not touch blocked T3 Code control-plane ports.
    public static func isValidLoopbackURL(_ url: URL) -> Bool {
        PiSecurityPolicy.isLoopbackURL(url)
    }

    /// Resolves `<baseURL>/v1/systemone` cleanly regardless of trailing slash or `/v1` suffix.
    public static func sidecarEndpointURL(from baseURL: URL) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let trimmed = (components?.path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty || trimmed == "v1" {
            components?.path = "/v1/systemone"
        } else if trimmed == "v1/systemone" || trimmed.hasSuffix("/v1/systemone") {
            components?.path = "/\(trimmed)"
        } else {
            components?.path = "/\(trimmed)/v1/systemone"
        }
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? baseURL.appendingPathComponent("v1/systemone")
    }

    // MARK: - Sidecar Wire Contract Helpers

    /// Encodes a `SystemOneRequest` into the `/v1/systemone` JSON wire contract.
    public static func buildSidecarRequestBody(_ request: SystemOneRequest) throws -> Data {
        let appContext = request.frontAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        let questionText = appContext.isEmpty
            ? "Which UI element should be clicked next for task: \(request.task)"
            : "Which UI element in \(appContext) should be clicked next for task: \(request.task)"

        let encodedCandidates: [[String: Any]] = request.candidates.map { candidate in
            var dict: [String: Any] = [
                "ref": candidate.ref,
                "role": candidate.role,
                "label": candidate.label,
            ]
            if let bbox = candidate.normalizedBBox, bbox.count == 4 {
                dict["bbox"] = bbox
            }
            return dict
        }

        let payload: [String: Any] = [
            "state": request.state,
            "questions": [
                "next_action": [
                    "question": questionText,
                    "options": request.options,
                ],
            ],
            "coords": "norm1000",
            "candidates": encodedCandidates,
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    /// Parses a `/v1/systemone` JSON response (`answers.next_action`) into a scored
    /// `SystemOneChoiceResult`, computing `margin = top1 - top2` when probabilities are
    /// present or `max(0, 2 * confidence - 1)` otherwise.
    public static func parseSidecarResponse(
        _ data: Data,
        request: SystemOneRequest,
        latencyMs: Double
    ) -> SystemOneChoiceResult? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let answers = root["answers"] as? [String: Any],
              let nextAction = answers["next_action"] as? [String: Any],
              let rawChoice = nextAction["choice"] as? String else {
            return nil
        }

        let choice = rawChoice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !choice.isEmpty else { return nil }

        var probabilities: [String: Double] = [:]
        if let rawProbs = nextAction["probabilities"] as? [String: Any] {
            for (optionKey, rawVal) in rawProbs {
                if let val = finiteDouble(rawVal) {
                    probabilities[optionKey] = val
                }
            }
        }

        guard let confidence = finiteDouble(nextAction["confidence"]) ?? probabilities[choice] else {
            return nil
        }

        let margin: Double
        if probabilities.count >= 2 {
            let sorted = probabilities.values.sorted(by: >)
            margin = max(0.0, sorted[0] - sorted[1])
        } else {
            margin = max(0.0, 2.0 * confidence - 1.0)
        }

        let matched = (choice == DriveFastChoiceSelector.escalateChoice)
            ? nil
            : matchCandidate(for: choice, in: request.candidates)

        return SystemOneChoiceResult(
            choice: choice,
            confidence: confidence,
            margin: margin,
            latencyMs: max(0.0, latencyMs),
            source: .sidecar,
            matchedCandidate: matched
        )
    }

    // MARK: - oMLX 1-Token Logprobs Helpers

    /// Maps options (`A`..`Z`, `a`..`z`, and `"0"` for `__escalate__`) and constructs
    /// compact system + user prompts for 1-token `top_logprobs` scoring.
    public static func buildOMLXLogprobsPrompts(
        for request: SystemOneRequest
    ) -> (system: String, user: String, letterToOption: [String: String]) {
        var letterToOption: [String: String] = [:]
        var choiceLines: [String] = []
        var letterIndex = 0
        var sawEscalate = false

        for option in request.options {
            if option == DriveFastChoiceSelector.escalateChoice {
                sawEscalate = true
                continue
            }
            guard letterIndex < optionLetters.count else { break }
            let letter = optionLetters[letterIndex]
            letterIndex += 1
            letterToOption[letter] = option
            choiceLines.append("\(letter)) \(option)")
        }

        // Always map "0" -> "__escalate__" so the model can explicitly abstain in 1 token.
        letterToOption[escalateLetter] = DriveFastChoiceSelector.escalateChoice
        if sawEscalate || !choiceLines.isEmpty {
            choiceLines.append("\(escalateLetter)) \(DriveFastChoiceSelector.escalateChoice) (uncertain or needs full agent)")
        }

        let system = """
        You are a fast macOS UI element selector. Given the task, app state, and labeled choices, reply with ONLY the single letter for the best UI element to click, or 0 if uncertain or if typing, scrolling, or multi-step reasoning is needed. Output a single character only.
        """

        var userSections: [String] = []
        let app = request.frontAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !app.isEmpty {
            userSections.append("App: \(app)")
        }
        userSections.append("Task: \(request.task)")
        let trimmedState = request.state.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedState.isEmpty {
            userSections.append("State:\n\(trimmedState)")
        }
        userSections.append("Choices:\n\(choiceLines.joined(separator: "\n"))")
        userSections.append("Answer (single character):")

        return (system: system, user: userSections.joined(separator: "\n\n"), letterToOption: letterToOption)
    }

    /// Aggregates whitespace-trimmed token probabilities over matched option letters using
    /// numerically stable `exp(logprob - maxLogprob)`, computes normalized softmax
    /// probabilities, and returns `confidence = top1` and `margin = top1 - top2`.
    public static func scoreFromTopLogprobs(
        _ topLogprobs: [String: Double],
        letterToOption: [String: String],
        request: SystemOneRequest,
        latencyMs: Double
    ) -> SystemOneChoiceResult? {
        guard !topLogprobs.isEmpty, !letterToOption.isEmpty else { return nil }

        var allFiniteLogprobs: [Double] = []
        allFiniteLogprobs.reserveCapacity(topLogprobs.count)
        var matchedEntries: [(letter: String, logprob: Double)] = []
        matchedEntries.reserveCapacity(topLogprobs.count)

        for (rawToken, logprob) in topLogprobs {
            guard logprob.isFinite else { continue }
            allFiniteLogprobs.append(logprob)
            let trimmedToken = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedToken.isEmpty, letterToOption[trimmedToken] != nil else { continue }
            matchedEntries.append((letter: trimmedToken, logprob: logprob))
        }

        guard !matchedEntries.isEmpty,
              let maxLogprob = allFiniteLogprobs.max() else {
            return nil
        }

        var unnormalizedByLetter: [String: Double] = [:]
        for entry in matchedEntries {
            unnormalizedByLetter[entry.letter, default: 0.0] += exp(entry.logprob - maxLogprob)
        }

        // Normalize across all finite top-k tokens so dominant non-option tokens
        // (e.g. a non-compliant model replying "I ...") properly lower option confidence
        // instead of inflating tiny option tails into false high confidence.
        let totalWeight = allFiniteLogprobs.reduce(0.0) { $0 + exp($1 - maxLogprob) }
        guard totalWeight.isFinite, totalWeight > 0 else {
            return nil
        }

        let sortedNormalized = unnormalizedByLetter
            .map { (letter: $0.key, prob: $0.value / totalWeight) }
            .sorted { lhs, rhs in
                if lhs.prob != rhs.prob { return lhs.prob > rhs.prob }
                return lhs.letter < rhs.letter
            }

        guard let top = sortedNormalized.first,
              let choice = letterToOption[top.letter] else {
            return nil
        }

        let top2Prob = sortedNormalized.count >= 2 ? sortedNormalized[1].prob : 0.0
        let confidence = top.prob
        let margin = max(0.0, confidence - top2Prob)
        let matched = (choice == DriveFastChoiceSelector.escalateChoice)
            ? nil
            : matchCandidate(for: choice, in: request.candidates)

        return SystemOneChoiceResult(
            choice: choice,
            confidence: confidence,
            margin: margin,
            latencyMs: max(0.0, latencyMs),
            source: .omlxLogprobs,
            matchedCandidate: matched
        )
    }

    // MARK: - Execution

    /// Executes a fast bounded System-1 choice according to `mode`.
    public func choose(_ request: SystemOneRequest) async -> SystemOneChoiceResult? {
        switch mode {
        case .off:
            return nil
        case .sidecarOnly:
            return await callSidecar(request).result
        case .omlxLogprobs:
            return await callOMLXLogprobs(request)
        case .auto:
            let endpoint = Self.sidecarEndpointURL(from: sidecarURL)
            if !negativeHealthCache.isMarkedOffline(for: endpoint) {
                let sidecarOutcome = await callSidecar(request)
                if sidecarOutcome.healthy {
                    negativeHealthCache.clearOffline(for: endpoint)
                    return sidecarOutcome.result
                }
                negativeHealthCache.markOffline(for: endpoint)
            }
            return await callOMLXLogprobs(request)
        }
    }

    // MARK: - Private Network Calls

    private func callSidecar(_ request: SystemOneRequest) async -> (result: SystemOneChoiceResult?, healthy: Bool) {
        let endpoint = Self.sidecarEndpointURL(from: sidecarURL)
        guard Self.isValidLoopbackURL(endpoint) else {
            return (nil, false)
        }
        guard let bodyData = try? Self.buildSidecarRequestBody(request) else {
            return (nil, false)
        }

        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = max(0.05, request.timeoutSeconds)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = bodyData

        let startDate = Date()
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes else {
                return (nil, false)
            }
            let latencyMs = Date().timeIntervalSince(startDate) * 1000.0
            guard let parsed = Self.parseSidecarResponse(data, request: request, latencyMs: latencyMs) else {
                return (nil, false)
            }
            return (parsed, true)
        } catch {
            return (nil, false)
        }
    }

    private func callOMLXLogprobs(_ request: SystemOneRequest) async -> SystemOneChoiceResult? {
        guard Self.isValidLoopbackURL(omlxBaseURL) else {
            return nil
        }
        let prompts = Self.buildOMLXLogprobsPrompts(for: request)
        guard var urlRequest = try? OpenAICompatClient.buildLogprobsChoiceURLRequest(
            modelId: omlxModelId,
            systemPrompt: prompts.system,
            userPrompt: prompts.user,
            baseURL: omlxBaseURL,
            apiKey: omlxApiKey,
            topLogprobs: 20,
            turn: InferenceTurnHeader.drive
        ),
        let requestURL = urlRequest.url,
        Self.isValidLoopbackURL(requestURL) else {
            return nil
        }

        urlRequest.timeoutInterval = max(0.05, request.timeoutSeconds)

        let startDate = Date()
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes else {
                return nil
            }
            let latencyMs = Date().timeIntervalSince(startDate) * 1000.0
            guard let topLogprobs = OpenAICompatClient.parseTopLogprobs(data) else {
                return nil
            }
            return Self.scoreFromTopLogprobs(
                topLogprobs,
                letterToOption: prompts.letterToOption,
                request: request,
                latencyMs: latencyMs
            )
        } catch {
            return nil
        }
    }

    // MARK: - Candidate & Value Helpers

    private static func matchCandidate(
        for choice: String,
        in candidates: [SystemOneCandidate]
    ) -> SystemOneCandidate? {
        let trimmed = choice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !candidates.isEmpty else { return nil }

        // 1. Match leading bracketed ref such as "[e1] button Compose" or "[e1]".
        if let bracketRef = extractLeadingBracketRef(from: trimmed) {
            if let exact = candidates.first(where: { $0.ref == bracketRef }) {
                return exact
            }
            let lowerRef = bracketRef.lowercased()
            if let caseInsensitive = candidates.first(where: { $0.ref.lowercased() == lowerRef }) {
                return caseInsensitive
            }
        }

        // 2. Direct ref match ("e1").
        if let exactRef = candidates.first(where: { $0.ref == trimmed }) {
            return exactRef
        }
        let lowerChoice = trimmed.lowercased()
        if let ciRef = candidates.first(where: { $0.ref.lowercased() == lowerChoice }) {
            return ciRef
        }

        // 3. Label match ("Compose").
        if let exactLabel = candidates.first(where: { !$0.label.isEmpty && $0.label == trimmed }) {
            return exactLabel
        }
        if let ciLabel = candidates.first(where: { !$0.label.isEmpty && $0.label.lowercased() == lowerChoice }) {
            return ciLabel
        }

        return nil
    }

    private static func extractLeadingBracketRef(from text: String) -> String? {
        guard text.hasPrefix("["),
              let closeIdx = text.firstIndex(of: "]") else {
            return nil
        }
        let inner = text[text.index(after: text.startIndex)..<closeIdx]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    private static func finiteDouble(_ rawValue: Any?) -> Double? {
        guard let rawValue, !(rawValue is Bool), let number = rawValue as? NSNumber else {
            return nil
        }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }
}
