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

enum SherpaWhisperTranscriptionError: LocalizedError {
    case modelNotInstalled
    case recognizerInitializationFailed
    case streamCreationFailed

    var errorDescription: String? {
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

final class SherpaWhisperTranscriptionProvider: BuddyTranscriptionProvider {
    struct ModelFiles: Sendable {
        let directory: URL
        let encoder: URL
        let decoder: URL
        let tokens: URL
    }

    private let languageLock = NSLock()
    private var _languageHint: String
    private let engine = WhisperEngine()

    init(languageHint: String = "") {
        self._languageHint = Self.normalizeLanguageHint(languageHint)
    }

    var languageHint: String {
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

    var displayName: String {
        languageHint == "bn" ? "Whisper বাংলা" : "Whisper (on-device)"
    }

    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        Self.isModelInstalled
    }

    var unavailableExplanation: String? {
        isConfigured ? nil : "Install offline Whisper STT via ./scripts/fetch-bengali-voice.sh"
    }

    static var isModelInstalled: Bool {
        locateModelDirectory() != nil
    }

    /// Preloads the ONNX Whisper recognizer on a background task so the first
    /// push-to-talk utterance decodes without cold-start latency.
    func warmUp() {
        let engine = self.engine
        Task.detached(priority: .utility) {
            await engine.warmUp()
        }
    }

    /// One-shot offline transcription helper reusing the warm resident `WhisperEngine`
    /// actor without loading a second Whisper ONNX model (used by Conversational Advocate).
    func transcribeSamples(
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

    func startStreamingSession(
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

    static func locateModelDirectory() -> URL? {
        locateModelFiles()?.directory
    }

    static func locateModelFiles() -> ModelFiles? {
        for candidate in candidateModelDirectories() {
            if let files = findModelFiles(inOrUnder: candidate) {
                return files
            }
        }
        return nil
    }

    private static func candidateModelDirectories() -> [URL] {
        var candidates: [URL] = []

        // 1) Bundled inside LocalClicky.app: Contents/Resources/sherpa/asr-whisper
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("sherpa/asr-whisper", isDirectory: true))
        }

        // 2) User Application Support: ~/Library/Application Support/LocalClicky/sherpa/asr-whisper
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("LocalClicky/sherpa/asr-whisper", isDirectory: true))
        }

        // 3) Development (`swift run` / repo checkout): walk up from executable to vendor/sherpa/asr-whisper
        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<6 {
            guard let current = directory else { break }
            candidates.append(current.appendingPathComponent("vendor/sherpa/asr-whisper", isDirectory: true))
            directory = current.deletingLastPathComponent()
        }

        return candidates
    }

    private static func findModelFiles(inOrUnder directory: URL) -> ModelFiles? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }

        if let direct = resolveModelFiles(in: directory) {
            return direct
        }

        // Check one level deep in case an archive folder (e.g. sherpa-onnx-whisper-turbo/)
        // was extracted directly inside asr-whisper/.
        guard let children = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let subdirectories = children
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        for subdir in subdirectories {
            if let nested = resolveModelFiles(in: subdir) {
                return nested
            }
        }

        return nil
    }

    private static func resolveModelFiles(in directory: URL) -> ModelFiles? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let files = contents
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        func firstMatching(_ predicate: (String) -> Bool) -> URL? {
            files.first { predicate($0.lastPathComponent.lowercased()) }
        }

        let encoder = firstMatching { $0.contains("encoder") && $0.hasSuffix(".int8.onnx") }
            ?? firstMatching { $0.contains("encoder") && $0.hasSuffix(".onnx") }
        let decoder = firstMatching { $0.contains("decoder") && $0.hasSuffix(".int8.onnx") }
            ?? firstMatching { $0.contains("decoder") && $0.hasSuffix(".onnx") }
        let tokens = firstMatching { $0.hasSuffix("tokens.txt") }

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

        guard let stream = SherpaOnnxCreateOfflineStream(recognizer.pointer) else {
            throw SherpaWhisperTranscriptionError.streamCreationFailed
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }

        "task".withCString { cKey in
            "transcribe".withCString { cValue in
                SherpaOnnxOfflineStreamSetOption(stream, cKey, cValue)
            }
        }

        let trimmedLanguage = languageHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmedLanguage.isEmpty {
            "language".withCString { cKey in
                trimmedLanguage.withCString { cLang in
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
            return ""
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(resultPtr) }

        guard let textPtr = resultPtr.pointee.text else {
            return ""
        }

        return Self.cleanTranscript(String(cString: textPtr))
    }

    private func ensureRecognizer() throws -> RecognizerHandle {
        if let handle {
            return handle
        }

        guard let files = SherpaWhisperTranscriptionProvider.locateModelFiles() else {
            throw SherpaWhisperTranscriptionError.modelNotInstalled
        }

        // strdup so C strings remain valid across the create call; sherpa-onnx copies
        // them internally, so we free immediately afterward.
        let cEncoder = strdup(files.encoder.path)
        let cDecoder = strdup(files.decoder.path)
        let cLanguage = strdup("")
        let cTask = strdup("transcribe")
        let cTokens = strdup(files.tokens.path)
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
        config.model_config.whisper.tail_paddings = -1
        config.model_config.tokens = UnsafePointer(cTokens)
        config.model_config.num_threads = 4
        config.model_config.provider = UnsafePointer(cProvider)
        config.decoding_method = UnsafePointer(cDecodingMethod)

        guard let recognizerPtr = withUnsafePointer(to: &config, { SherpaOnnxCreateOfflineRecognizer($0) }) else {
            print("⚠️ SherpaWhisper: failed to create offline recognizer from \(files.directory.path)")
            throw SherpaWhisperTranscriptionError.recognizerInitializationFailed
        }

        let created = RecognizerHandle(pointer: recognizerPtr)
        self.handle = created
        print("🎙️ SherpaWhisper: loaded on-device model from \(files.directory.path)")
        return created
    }

    private static func cleanTranscript(_ raw: String) -> String {
        var text = raw

        // Strip any Whisper control tokens (<|...|>) if emitted.
        if let regex = try? NSRegularExpression(pattern: "<\\|[^|]+\\|>", options: []) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }

        // Strip common Whisper silence / non-speech hallucination markers.
        let artifactPattern = #"(?i)(?:\[(?:blank_audio|silence|inaudible|no\s+speech|music|applause|laughter)\]|\((?:silence|inaudible|blank\s+audio|music|applause|laughter)\))"#
        if let regex = try? NSRegularExpression(pattern: artifactPattern, options: []) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }

        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Push-to-Talk Offline Decoding Session

private final class SherpaWhisperTranscriptionSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 8.0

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
        let incomingCount = pcmData.count / MemoryLayout<Int16>.size
        guard incomingCount > 0 else { return }

        let remainingCapacity = Self.maximumSampleCount - samples.count
        let countToAppend = min(incomingCount, remainingCapacity)
        guard countToAppend > 0 else { return }

        var int16Samples = [Int16](repeating: 0, count: countToAppend)
        _ = int16Samples.withUnsafeMutableBytes { destination in
            pcmData.copyBytes(to: destination, count: countToAppend * MemoryLayout<Int16>.size)
        }

        samples.reserveCapacity(samples.count + countToAppend)
        for sample in int16Samples {
            samples.append(Float(Int16(littleEndian: sample)) / 32768.0)
        }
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
