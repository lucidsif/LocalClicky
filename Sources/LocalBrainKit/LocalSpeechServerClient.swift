//
//  LocalSpeechServerClient.swift
//  LocalBrainKit
//
//  Loopback-only HTTP client for the shared Mac Studio dual-worker speech
//  sidecar (`~/code/inkling-eval/voice_stack/speech_server.py`, default
//  `http://127.0.0.1:8301`). Never transmits audio or text off-machine.
//

import Foundation

/// Health snapshot returned by `GET /health` on the local speech sidecar.
public struct LocalSpeechServerHealth: Equatable, Sendable, Codable {
    public let ok: Bool
    public let dualWorker: Bool?
    public let sttBackend: String?
    public let ttsBackend: String?
    public let sampleRate: Int?

    public init(
        ok: Bool,
        dualWorker: Bool? = nil,
        sttBackend: String? = nil,
        ttsBackend: String? = nil,
        sampleRate: Int? = nil
    ) {
        self.ok = ok
        self.dualWorker = dualWorker
        self.sttBackend = sttBackend
        self.ttsBackend = ttsBackend
        self.sampleRate = sampleRate
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case dualWorker = "dual_worker"
        case sttBackend = "stt_backend"
        case ttsBackend = "tts_backend"
        case sampleRate = "sample_rate"
    }
}

/// Transcription payload returned by `POST /v1/audio/transcriptions`.
/// All diagnostic fields are optional so plain OpenAI `{"text": "..."}` responses
/// decode identically alongside extended `speech_server.py` metrics.
public struct LocalSpeechTranscriptionResult: Equatable, Sendable, Codable {
    public let text: String
    public let lang: String?
    public let bengaliChars: Int?
    public let devanagariChars: Int?
    public let devanagariBleedRate: Double?
    public let bengaliRatio: Double?

    public init(
        text: String,
        lang: String? = nil,
        bengaliChars: Int? = nil,
        devanagariChars: Int? = nil,
        devanagariBleedRate: Double? = nil,
        bengaliRatio: Double? = nil
    ) {
        self.text = text
        self.lang = lang
        self.bengaliChars = bengaliChars
        self.devanagariChars = devanagariChars
        self.devanagariBleedRate = devanagariBleedRate
        self.bengaliRatio = bengaliRatio
    }

    enum CodingKeys: String, CodingKey {
        case text
        case lang
        case bengaliChars = "bengali_chars"
        case devanagariChars = "devanagari_chars"
        case devanagariBleedRate = "devanagari_bleed_rate"
        case bengaliRatio = "bengali_ratio"
    }
}

/// Errors thrown by `LocalSpeechServerClient`.
public enum LocalSpeechServerError: Error, LocalizedError, Equatable, Sendable {
    case nonLoopbackURL(String)
    case httpStatus(Int)
    case emptyResponse
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackURL(let urlString):
            return "Refused non-loopback speech server URL: \(urlString)"
        case .httpStatus(let code):
            return "Local speech server returned HTTP \(code)."
        case .emptyResponse:
            return "Local speech server returned an empty response."
        case .invalidResponse:
            return "Local speech server returned an unreadable response."
        }
    }
}

/// Loopback-only HTTP client for local STT (`POST /v1/audio/transcriptions`) and
/// TTS (`POST /v1/audio/speech`) served by the Mac Studio speech sidecar.
public final class LocalSpeechServerClient: Sendable {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:8301")!

    public let baseURL: URL
    private let session: URLSession

    public init(
        baseURL: URL = LocalSpeechServerClient.defaultBaseURL,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.waitsForConnectivity = false
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Loopback validation & URL helpers

    /// Accepts ONLY `http`/`https` targeting loopback hosts (`127.0.0.1`, `localhost`, or `::1`),
    /// and rejects T3 Code control-plane ports (`3773`, `3774`).
    public static func isLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.lowercased() else {
            return false
        }
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard host == "127.0.0.1" || host == "localhost" || host == "::1" else {
            return false
        }
        return !PiSecurityPolicy.isBlockedURL(url)
    }

    /// Maps a `SpokenLanguage` to the default voice name exposed by the speech sidecar.
    public static func recommendedVoice(for language: SpokenLanguage) -> String {
        switch language {
        case .bengali:
            return "Bengali (Female)"
        case .english:
            return "English (Female)"
        }
    }

    /// Builds a deterministic RFC 7578 `multipart/form-data` payload containing
    /// `file` (`audio.wav`, `audio/wav`) and an optional `language` field.
    public static func buildMultipartBody(
        wavData: Data,
        language: String?,
        boundary: String
    ) -> Data {
        var body = Data()
        let crlf = "\r\n"

        body.appendUTF8("--\(boundary)\(crlf)")
        body.appendUTF8("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\(crlf)")
        body.appendUTF8("Content-Type: audio/wav\(crlf)\(crlf)")
        body.append(wavData)
        body.appendUTF8(crlf)

        if let trimmedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedLanguage.isEmpty {
            body.appendUTF8("--\(boundary)\(crlf)")
            body.appendUTF8("Content-Disposition: form-data; name=\"language\"\(crlf)\(crlf)")
            body.appendUTF8(trimmedLanguage)
            body.appendUTF8(crlf)
        }

        body.appendUTF8("--\(boundary)--\(crlf)")
        return body
    }

    // MARK: - Network methods

    /// Probes `GET <baseURL>/health`. Returns the decoded health struct only when
    /// the URL is loopback, HTTP status is 200, and `ok == true`.
    public func checkHealth(timeoutSeconds: TimeInterval = 0.8) async -> LocalSpeechServerHealth? {
        guard Self.isLoopbackURL(baseURL) else { return nil }
        let url = endpointURL(path: "/health")
        guard Self.isLoopbackURL(url) else { return nil }

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
                return nil
            }
            let health = try JSONDecoder().decode(LocalSpeechServerHealth.self, from: data)
            return health.ok ? health : nil
        } catch {
            return nil
        }
    }

    /// Transcribes WAV audio via `POST <baseURL>/v1/audio/transcriptions`.
    public func transcribe(
        wavData: Data,
        language: String? = nil,
        timeoutSeconds: TimeInterval = 12.0
    ) async throws -> LocalSpeechTranscriptionResult {
        guard Self.isLoopbackURL(baseURL) else {
            throw LocalSpeechServerError.nonLoopbackURL(baseURL.absoluteString)
        }
        let url = endpointURL(path: "/v1/audio/transcriptions")
        guard Self.isLoopbackURL(url) else {
            throw LocalSpeechServerError.nonLoopbackURL(url.absoluteString)
        }

        let boundary = "LocalClicky-\(UUID().uuidString)"
        let body = Self.buildMultipartBody(wavData: wavData, language: language, boundary: boundary)

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LocalSpeechServerError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw LocalSpeechServerError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else {
            throw LocalSpeechServerError.emptyResponse
        }
        do {
            return try JSONDecoder().decode(LocalSpeechTranscriptionResult.self, from: data)
        } catch {
            throw LocalSpeechServerError.invalidResponse
        }
    }

    /// Synthesizes speech audio via `POST <baseURL>/v1/audio/speech`.
    public func synthesizeSpeech(
        text: String,
        voice: String,
        responseFormat: String = "wav",
        timeoutSeconds: TimeInterval = 12.0
    ) async throws -> Data {
        guard Self.isLoopbackURL(baseURL) else {
            throw LocalSpeechServerError.nonLoopbackURL(baseURL.absoluteString)
        }
        let url = endpointURL(path: "/v1/audio/speech")
        guard Self.isLoopbackURL(url) else {
            throw LocalSpeechServerError.nonLoopbackURL(url.absoluteString)
        }

        let payload = SpeechSynthesisPayload(
            input: text,
            voice: voice,
            responseFormat: responseFormat
        )
        let bodyData = try JSONEncoder().encode(payload)

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LocalSpeechServerError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw LocalSpeechServerError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else {
            throw LocalSpeechServerError.emptyResponse
        }
        return data
    }

    // MARK: - Private helpers

    private struct SpeechSynthesisPayload: Encodable {
        let input: String
        let voice: String
        let responseFormat: String

        enum CodingKeys: String, CodingKey {
            case input
            case voice
            case responseFormat = "response_format"
        }
    }

    private func endpointURL(path: String) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let basePath = (components?.path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedSuffix = path.hasPrefix("/") ? path : "/\(path)"
        if basePath.isEmpty {
            components?.path = normalizedSuffix
        } else if basePath == "v1" && normalizedSuffix.hasPrefix("/v1/") {
            components?.path = normalizedSuffix
        } else {
            components?.path = "/\(basePath)\(normalizedSuffix)"
        }
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        if let encoded = string.data(using: .utf8) {
            append(encoded)
        }
    }
}
