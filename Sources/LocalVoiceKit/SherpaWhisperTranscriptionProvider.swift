//
//  SherpaWhisperTranscriptionProvider.swift
//  LocalClicky
//
//  100% on-device multilingual speech-to-text backed by sherpa-onnx's offline
//  Whisper recognizer (CSherpaOnnx). Supports Bengali ("bn"), English ("en"),
//  and automatic language detection ("") without touching Apple's Speech
//  framework or any network service.
//

import AVFoundation
import CSherpaOnnx
import Foundation
import LocalBrainKit

public enum SherpaWhisperTranscriptionError: LocalizedError {
    case modelNotInstalled
    case recognizerInitializationFailed
    case streamCreationFailed

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled:
            return "Install offline Whisper STT via ./scripts/fetch-bengali-voice.sh"
        case .recognizerInitializationFailed:
            return "Could not load the on-device Whisper speech model."
        case .streamCreationFailed:
            return "Could not start an on-device Whisper transcription stream."
        }
    }
}

public final class SherpaWhisperTranscriptionProvider: BuddyTranscriptionProvider {
    /// Shared process-wide instance so push-to-talk dictation, Speech Server fallback,
    /// and Conversational Advocate reuse a single warm Whisper ONNX recognizer in RAM.
    public static let shared = SherpaWhisperTranscriptionProvider(languageHint: "")

    public struct ModelFiles: Sendable {
        public let directory: URL
        public let encoder: URL
        public let decoder: URL
        public let tokens: URL
    }

    private let languageLock = NSLock()
    private var _languageHint: String
    private let engine = WhisperEngine()

    public init(languageHint: String = "") {
        self._languageHint = Self.normalizeLanguageHint(languageHint)
    }

    public var languageHint: String {
        get {
            languageLock.lock()
            defer { languageLock.unlock() }
            return _languageHint
        }
        set {
            let normalized = Self.normalizeLanguageHint(newValue)
            languageLock.lock()
            _languageHint = normalized
            languageLock.unlock()
        }
    }

    public var displayName: String {
        languageHint == "bn" ? "Whisper বাংলা" : "Whisper (on-device)"
    }

    public let requiresSpeechRecognitionPermission = false

    public var isConfigured: Bool {
        Self.isModelInstalled
    }

    public var unavailableExplanation: String? {
        isConfigured ? nil : "Install offline Whisper STT via ./scripts/fetch-bengali-voice.sh"
    }

    public static var isModelInstalled: Bool {
        locateModelDirectory() != nil
    }

    /// Preloads the ONNX Whisper recognizer on a background task so the first
    /// push-to-talk utterance decodes without cold-start latency.
    public func warmUp() {
        let engine = self.engine
        Task.detached(priority: .utility) {
            await engine.warmUp()
        }
    }

    /// One-shot offline transcription helper reusing the warm resident `WhisperEngine`
    /// actor without loading a second Whisper ONNX model (used by Conversational Advocate).
    public func transcribeSamples(
        _ samples: [Float],
        sampleRate: Int32 = 16_000,
        languageHint: String? = nil
    ) async -> String? {
        guard samples.count >= 1_600, Self.locateModelFiles() != nil else {
            return nil
        }

        let effectiveHint = languageHint.map(Self.normalizeLanguageHint) ?? self.languageHint
        let engine = self.engine
        let rawText: String? = await Task.detached(priority: .userInitiated) {
            try? await engine.transcribe(
                samples: samples,
                sampleRate: sampleRate,
                languageHint: effectiveHint
            )
        }.value

        guard let trimmed = rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard Self.locateModelFiles() != nil else {
            throw SherpaWhisperTranscriptionError.modelNotInstalled
        }

        // Kick off lazy model load while the user is speaking so the recognizer
        // is already warm by key-up. Calls into the actor serialize cleanly.
        let engine = self.engine
        Task.detached(priority: .userInitiated) {
            await engine.warmUp()
        }

        let hint = self.languageHint
        return SherpaWhisperTranscriptionSession(
            engine: engine,
            languageHint: hint,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    // MARK: - Model Discovery

    public static func locateModelDirectory() -> URL? {
        locateModelFiles()?.directory
    }

    public static func locateModelFiles() -> ModelFiles? {
        SherpaModelLocator.findModel(subpath: "asr-whisper") { directory in
            resolveModelFiles(in: directory)
        }
    }

    private static func resolveModelFiles(in directory: URL) -> ModelFiles? {
        let encoder = SherpaModelLocator.preferredOnnxFile(in: directory, matching: "encoder", preferInt8: true)
        let decoder = SherpaModelLocator.preferredOnnxFile(in: directory, matching: "decoder", preferInt8: true)

        let fm = FileManager.default
        let tokens: URL? = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ))?
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .first { $0.lastPathComponent.lowercased().hasSuffix("tokens.txt") }

        guard let encoder, let decoder, let tokens else {
            return nil
        }

        return ModelFiles(
            directory: directory,
            encoder: encoder,
            decoder: decoder,
            tokens: tokens
        )
    }

    private static func normalizeLanguageHint(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Warm Resident Whisper Engine

private actor WhisperEngine {
    private struct RecognizerHandle: @unchecked Sendable {
        let pointer: OpaquePointer
    }

    private var handle: RecognizerHandle?
    private var modelFiles: SherpaWhisperTranscriptionProvider.ModelFiles?
    private var resolvedTokensPath: String?
    private var currentConfigLanguage: String = ""
    private var currentConfigTailPaddings: Int32 = -1

    deinit {
        if let handle {
            SherpaOnnxDestroyOfflineRecognizer(handle.pointer)
        }
    }

    func warmUp() {
        _ = try? ensureRecognizer()
    }

    func transcribe(
        samples: [Float],
        sampleRate: Int32 = 16_000,
        languageHint: String
    ) throws -> String {
        let recognizer = try ensureRecognizer()
        let trimmedLanguage = languageHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let targetCount = WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(
            sampleCount: samples.count,
            sampleRate: Int(sampleRate),
            languageHint: trimmedLanguage
        )
        let paddedSamples: [Float]
        let tailPaddings: Int32
        if targetCount > samples.count {
            var buffer = [Float](repeating: 0, count: targetCount)
            buffer.replaceSubrange(0..<samples.count, with: samples)
            paddedSamples = buffer
            tailPaddings = 100
        } else {
            paddedSamples = samples
            tailPaddings = -1
        }

        let pass1 = try decodePass(
            recognizer: recognizer,
            samples: paddedSamples,
            sampleRate: sampleRate,
            language: trimmedLanguage,
            tailPaddings: tailPaddings
        )
        let cleanedPass1 = Self.cleanTranscript(pass1.decoded)

        if trimmedLanguage.isEmpty,
           WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(
               detectedLanguage: pass1.detectedLanguage,
               transcript: pass1.decoded
           ) {
            let retry = try decodePass(
                recognizer: recognizer,
                samples: paddedSamples,
                sampleRate: sampleRate,
                language: "bn",
                tailPaddings: tailPaddings
            )
            let cleanedRetry = Self.cleanTranscript(retry.decoded)
            if !cleanedRetry.isEmpty {
                let retryHasBengali = SpokenLanguageDetector.containsBengaliScript(cleanedRetry)
                let normalizedDetected = pass1.detectedLanguage
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let pass1NeedsReplacement = cleanedPass1.isEmpty
                    || SpokenLanguageDetector.containsDevanagariScript(cleanedPass1)
                    || normalizedDetected != "en"
                if retryHasBengali || pass1NeedsReplacement {
                    return cleanedRetry
                }
            }
        }

        return cleanedPass1
    }

    private func decodePass(
        recognizer: RecognizerHandle,
        samples: [Float],
        sampleRate: Int32,
        language: String,
        tailPaddings: Int32
    ) throws -> (decoded: String, detectedLanguage: String) {
        applyWhisperConfig(handle: recognizer, language: language, tailPaddings: tailPaddings)

        guard let stream = SherpaOnnxCreateOfflineStream(recognizer.pointer) else {
            throw SherpaWhisperTranscriptionError.streamCreationFailed
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }

        "task".withCString { cKey in
            "transcribe".withCString { cValue in
                SherpaOnnxOfflineStreamSetOption(stream, cKey, cValue)
            }
        }

        if !language.isEmpty {
            "language".withCString { cKey in
                language.withCString { cLang in
                    SherpaOnnxOfflineStreamSetOption(stream, cKey, cLang)
                }
            }
        }

        samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress, !buffer.isEmpty else { return }
            SherpaOnnxAcceptWaveformOffline(stream, sampleRate, baseAddress, Int32(buffer.count))
        }

        SherpaOnnxDecodeOfflineStream(recognizer.pointer, stream)

        guard let resultPtr = SherpaOnnxGetOfflineStreamResult(stream) else {
            return ("", "")
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(resultPtr) }

        let detectedLang = resultPtr.pointee.lang.map { String(cString: $0) } ?? ""
        guard let textPtr = resultPtr.pointee.text else {
            return ("", detectedLang)
        }

        let rawText = String(cString: textPtr)
        let decoded = WhisperTokenUTF8Bridge.decodeEscapedBytes(rawText)
        return (decoded, detectedLang)
    }

    private func applyWhisperConfig(
        handle: RecognizerHandle,
        language: String,
        tailPaddings: Int32
    ) {
        guard language != currentConfigLanguage || tailPaddings != currentConfigTailPaddings else {
            return
        }
        guard let files = modelFiles, let tokensPath = resolvedTokensPath else {
            return
        }

        withWhisperConfig(
            files: files,
            tokensPath: tokensPath,
            language: language,
            tailPaddings: tailPaddings
        ) { configPtr in
            SherpaOnnxOfflineRecognizerSetConfig(handle.pointer, configPtr)
        }
        currentConfigLanguage = language
        currentConfigTailPaddings = tailPaddings
    }

    private func ensureRecognizer() throws -> RecognizerHandle {
        if let handle {
            return handle
        }

        guard let files = SherpaWhisperTranscriptionProvider.locateModelFiles() else {
            throw SherpaWhisperTranscriptionError.modelNotInstalled
        }

        let utf8SafeTokensURL = Self.prepareUTF8SafeTokensFile(from: files.tokens)
        let tokensPath = utf8SafeTokensURL.path

        guard let recognizerPtr = withWhisperConfig(
            files: files,
            tokensPath: tokensPath,
            language: "",
            tailPaddings: -1,
            { SherpaOnnxCreateOfflineRecognizer($0) }
        ) else {
            print("⚠️ SherpaWhisper: failed to create offline recognizer from \(files.directory.path)")
            throw SherpaWhisperTranscriptionError.recognizerInitializationFailed
        }

        let created = RecognizerHandle(pointer: recognizerPtr)
        self.handle = created
        self.modelFiles = files
        self.resolvedTokensPath = tokensPath
        self.currentConfigLanguage = ""
        self.currentConfigTailPaddings = -1
        print("🎙️ SherpaWhisper: loaded on-device model from \(files.directory.path)")
        return created
    }

    private func withWhisperConfig<T>(
        files: SherpaWhisperTranscriptionProvider.ModelFiles,
        tokensPath: String,
        language: String,
        tailPaddings: Int32,
        _ body: (UnsafePointer<SherpaOnnxOfflineRecognizerConfig>) -> T
    ) -> T {
        // strdup so C strings remain valid across the create/set-config call;
        // sherpa-onnx copies them internally, so we free immediately afterward.
        let cEncoder = strdup(files.encoder.path)
        let cDecoder = strdup(files.decoder.path)
        let cLanguage = strdup(language)
        let cTask = strdup("transcribe")
        let cTokens = strdup(tokensPath)
        let cProvider = strdup("cpu")
        let cDecodingMethod = strdup("greedy_search")
        defer {
            free(cEncoder)
            free(cDecoder)
            free(cLanguage)
            free(cTask)
            free(cTokens)
            free(cProvider)
            free(cDecodingMethod)
        }

        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = 16_000
        config.feat_config.feature_dim = 80
        config.model_config.whisper.encoder = UnsafePointer(cEncoder)
        config.model_config.whisper.decoder = UnsafePointer(cDecoder)
        config.model_config.whisper.language = UnsafePointer(cLanguage)
        config.model_config.whisper.task = UnsafePointer(cTask)
        config.model_config.whisper.tail_paddings = tailPaddings
        config.model_config.tokens = UnsafePointer(cTokens)
        config.model_config.num_threads = Int32(min(max(4, ProcessInfo.processInfo.activeProcessorCount / 2), 8))
        config.model_config.provider = UnsafePointer(cProvider)
        config.decoding_method = UnsafePointer(cDecodingMethod)

        return withUnsafePointer(to: &config, body)
    }

    private static func prepareUTF8SafeTokensFile(from tokensURL: URL) -> URL {
        let fm = FileManager.default
        let resourceValues = try? tokensURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSize = resourceValues?.fileSize ?? 0
        let modMillis = Int64(((resourceValues?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000.0).rounded())
        let rawStem = tokensURL.deletingPathExtension().lastPathComponent
        let safeStem = String(rawStem.unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            let isSafe = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || scalar == "-" || scalar == "_"
            return isSafe ? Character(scalar) : "_"
        })
        let cacheKey = "\(safeStem)-\(fileSize)-\(modMillis)"
        let cachedURL = fm.temporaryDirectory
            .appendingPathComponent("localclicky-whisper-tokens-\(cacheKey).txt")

        if let existingSize = (try? cachedURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           existingSize > 0 {
            return cachedURL
        }

        do {
            let rawTokens = try String(contentsOf: tokensURL, encoding: .utf8)
            let escaped = WhisperTokenUTF8Bridge.escapeInvalidUTF8TokensTable(rawTokens)
            try escaped.write(to: cachedURL, atomically: true, encoding: .utf8)
            return cachedURL
        } catch {
            print("⚠️ SherpaWhisper: failed to cache UTF-8-safe tokens (\(error)); falling back to \(tokensURL.lastPathComponent)")
            return tokensURL
        }
    }

    private static func cleanTranscript(_ raw: String) -> String {
        SpokenLanguageDetector.stripWhisperArtifacts(raw)
    }
}

// MARK: - Push-to-Talk Offline Decoding Session

private final class SherpaWhisperTranscriptionSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 12.0

    private static let targetSampleRate: Double = 16_000
    private static let minimumSampleCount = 1_600      // ~0.1 s at 16 kHz
    private static let maximumSampleCount = 16_000 * 60 // 60 s safety cap

    private let engine: WhisperEngine
    private let languageHint: String
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let lock = NSLock()
    private let converter = BuddyPCM16AudioConverter(targetSampleRate: SherpaWhisperTranscriptionSession.targetSampleRate)
    private var samples: [Float] = []
    private var isCancelled = false
    private var hasRequestedFinalTranscript = false
    private var decodeTask: Task<Void, Never>?

    init(
        engine: WhisperEngine,
        languageHint: String,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.engine = engine
        self.languageHint = languageHint
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
        self.samples.reserveCapacity(16_000 * 4)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        guard !isCancelled, !hasRequestedFinalTranscript else { return }
        guard samples.count < Self.maximumSampleCount else { return }

        guard let pcmData = converter.convertToPCM16Data(from: audioBuffer) else { return }
        let bytesPerSample = MemoryLayout<Int16>.size
        let incomingCount = pcmData.count / bytesPerSample
        guard incomingCount > 0 else { return }

        let remainingCapacity = Self.maximumSampleCount - samples.count
        let countToAppend = min(incomingCount, remainingCapacity)
        guard countToAppend > 0 else { return }

        let byteCount = countToAppend * bytesPerSample
        let boundedPCM = (byteCount == pcmData.count) ? pcmData : pcmData.prefix(byteCount)
        samples.append(contentsOf: BuddyPCM16AudioConverter.floatSamples(fromPCM16Data: boundedPCM))
    }

    func requestFinalTranscript() {
        let capturedSamples: [Float]
        lock.lock()
        guard !isCancelled, !hasRequestedFinalTranscript else {
            lock.unlock()
            return
        }
        hasRequestedFinalTranscript = true
        capturedSamples = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()

        guard capturedSamples.count >= Self.minimumSampleCount else {
            deliverFinalTranscript("")
            return
        }

        let engine = self.engine
        let languageHint = self.languageHint
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let text = try await engine.transcribe(
                    samples: capturedSamples,
                    sampleRate: Int32(Self.targetSampleRate),
                    languageHint: languageHint
                )
                guard !Task.isCancelled else { return }
                self.deliverFinalTranscript(text)
            } catch {
                guard !Task.isCancelled else { return }
                self.deliverError(error)
            }
        }

        lock.lock()
        if isCancelled {
            lock.unlock()
            task.cancel()
        } else {
            decodeTask = task
            lock.unlock()
        }
    }

    func cancel() {
        lock.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        let taskToCancel = decodeTask
        decodeTask = nil
        samples.removeAll(keepingCapacity: false)
        lock.unlock()

        guard !alreadyCancelled else { return }
        taskToCancel?.cancel()
    }

    private func deliverFinalTranscript(_ text: String) {
        lock.lock()
        let cancelled = isCancelled
        decodeTask = nil
        lock.unlock()
        guard !cancelled else { return }

        onTranscriptUpdate(text)
        onFinalTranscriptReady(text)
    }

    private func deliverError(_ error: Error) {
        lock.lock()
        let cancelled = isCancelled
        decodeTask = nil
        lock.unlock()
        guard !cancelled else { return }

        onError(error)
    }

    deinit {
        cancel()
    }
}
