//
//  PiperSpeechSynthesisClient.swift
//  LocalClicky
//
//  On-device neural text-to-speech. Plays a Piper/VITS voice (bundled English
//  en_US-ryan-medium, or optional Bengali vits-coqui-bn-custom_female) via
//  the sherpa-onnx runtime, linked in-process through its C API so the model is
//  loaded once and every subsequent utterance synthesizes in well under a tenth
//  of a second (≈20× real-time on an M2). This is the natural-sounding
//  replacement for the robotic compact AVSpeechSynthesizer voices.
//
//  Why in-process instead of shelling out to a CLI: invoking a TTS binary per
//  utterance reloads the ~60 MB model every time (~2-3 s). Holding the model
//  resident makes synthesis effectively instant.
//

import CSherpaOnnx
import Foundation
import LocalBrainKit

@MainActor
public final class PiperSpeechSynthesisClient: SpeechSynthesizing {

    private struct VoiceModelFiles {
        let modelURL: URL
        let tokensURL: URL
        /// Optional `espeak-ng-data` directory. Character-level VITS models
        /// (such as `vits-coqui-bn-custom_female`) must pass an empty `data_dir`.
        let dataDirURL: URL?
    }

    private struct KokoroVoiceModelFiles {
        let modelURL: URL
        let voicesURL: URL
        let tokensURL: URL
        let dataDirURL: URL
    }

    public let language: SpokenLanguage

    /// Opaque `const SherpaOnnxOfflineTts *`. Wrapped so it can cross to the
    /// synthesis background task; owned by `SynthesisEngine` so it is never
    /// freed while `SherpaOnnxOfflineTtsGenerateWithConfig` is running.
    private struct TTSHandle: @unchecked Sendable { let pointer: OpaquePointer }
    private let sampleRate: Int

    /// All synthesis goes through this one actor so calls into the shared TTS
    /// handle are strictly serialized — see `SynthesisEngine` for why that
    /// matters.
    private let engine: SynthesisEngine

    /// Shared sequential WAV player so successive streamed sentences play back-to-back
    /// without overlapping or race-induced cutoffs.
    private let audioPlayer = SequentialWAVAudioPlayer()
    public var isPlaying: Bool { audioPlayer.isPlaying }
    /// Bumped on every `stopPlayback()` so an in-flight synthesis from a
    /// cancelled turn is discarded instead of playing after Escape / barge-in.
    private var playbackGeneration: UInt64 = 0
    /// Called when a clip queued with an id starts playing (see SpeechSynthesizing).
    public var onClipStart: (@MainActor (SpeechClipStart) -> Void)? {
        get { audioPlayer.onClipStart }
        set { audioPlayer.onClipStart = newValue }
    }

    /// Returns nil if the bundled English voice can't be found or the model won't load,
    /// so the coordinator can fall back to the Apple voice. (A factory rather
    /// than a failable `init()` to avoid colliding with `NSObject.init()`.)
    public static func make() -> PiperSpeechSynthesisClient? {
        guard let voiceDirectory = locateVoiceDirectory() else { return nil }
        let files = VoiceModelFiles(
            modelURL: voiceDirectory.appendingPathComponent("en_US-ryan-medium.onnx"),
            tokensURL: voiceDirectory.appendingPathComponent("tokens.txt"),
            dataDirURL: voiceDirectory.appendingPathComponent("espeak-ng-data")
        )
        return PiperSpeechSynthesisClient(language: .english, files: files)
    }

    /// True if an optional on-device Kokoro-82M English model (`sherpa/voice-kokoro`)
    /// is present on disk in any of the searched locations.
    public static var isKokoroEnglishInstalled: Bool {
        locateKokoroVoiceFiles() != nil
    }

    /// Loads the optional on-device Kokoro-82M English voice placed under
    /// `sherpa/voice-kokoro`, or returns nil if not installed or unable to load.
    public static func makeKokoroEnglish() -> PiperSpeechSynthesisClient? {
        guard let files = locateKokoroVoiceFiles() else { return nil }
        return PiperSpeechSynthesisClient(kokoroFiles: files)
    }

    /// True if an optional on-device Bengali VITS model (`sherpa/voice-bn`) is
    /// present on disk in any of the searched locations.
    public static var isBengaliModelInstalled: Bool {
        locateBengaliVoiceFiles() != nil
    }

    /// Loads the optional on-device Bengali neural VITS voice
    /// (`vits-coqui-bn-custom_female` or another VITS `.onnx` + `tokens.txt`
    /// placed under `sherpa/voice-bn`), or returns nil if not installed or
    /// unable to load.
    public static func makeBengali() -> PiperSpeechSynthesisClient? {
        guard let files = locateBengaliVoiceFiles() else { return nil }
        return PiperSpeechSynthesisClient(language: .bengali, files: files)
    }

    private init?(kokoroFiles: KokoroVoiceModelFiles) {
        let modelPath = kokoroFiles.modelURL.path
        let voicesPath = kokoroFiles.voicesURL.path
        let tokensPath = kokoroFiles.tokensURL.path
        let dataDirPath = kokoroFiles.dataDirURL.path

        let cModel = strdup(modelPath)
        let cVoices = strdup(voicesPath)
        let cTokens = strdup(tokensPath)
        let cData = strdup(dataDirPath)
        let cLang = strdup("en-us")
        let cProvider = strdup("cpu")
        defer {
            free(cModel)
            free(cVoices)
            free(cTokens)
            free(cData)
            free(cLang)
            free(cProvider)
        }

        var config = SherpaOnnxOfflineTtsConfig()
        config.model.kokoro.model = UnsafePointer(cModel)
        config.model.kokoro.voices = UnsafePointer(cVoices)
        config.model.kokoro.tokens = UnsafePointer(cTokens)
        config.model.kokoro.data_dir = UnsafePointer(cData)
        config.model.kokoro.length_scale = 1.0
        config.model.kokoro.lang = UnsafePointer(cLang)
        config.model.num_threads = 4
        config.model.provider = UnsafePointer(cProvider)
        config.max_num_sentences = 1
        config.silence_scale = 0.2

        guard let ttsPointer = withUnsafePointer(to: &config, { SherpaOnnxCreateOfflineTts($0) }) else {
            return nil
        }
        let ttsHandle = TTSHandle(pointer: ttsPointer)
        self.language = .english
        self.sampleRate = Int(SherpaOnnxOfflineTtsSampleRate(ttsPointer))
        self.engine = SynthesisEngine(handle: ttsHandle)
    }

    private init?(language: SpokenLanguage, files: VoiceModelFiles) {
        let modelPath = files.modelURL.path
        let tokensPath = files.tokensURL.path
        let dataDirPath = files.dataDirURL?.path ?? ""

        // strdup so the C strings outlive the call; sherpa copies them internally,
        // so we free right after creating the engine.
        let cModel = strdup(modelPath)
        let cTokens = strdup(tokensPath)
        let cData = strdup(dataDirPath)
        let cProvider = strdup("cpu")
        defer { free(cModel); free(cTokens); free(cData); free(cProvider) }

        var config = SherpaOnnxOfflineTtsConfig()
        config.model.vits.model = UnsafePointer(cModel)
        config.model.vits.tokens = UnsafePointer(cTokens)
        config.model.vits.data_dir = UnsafePointer(cData)
        // Tighter stochastic variance for English Piper VITS prevents second-half
        // duration-predictor blabber and short-phrase mumbling while keeping voices natural-sounding.
        config.model.vits.noise_scale = (language == .english) ? 0.38 : 0.55
        config.model.vits.noise_scale_w = (language == .english) ? 0.38 : 0.60
        config.model.vits.length_scale = 1.0
        // Four threads keeps real-time factor near 0.05 on M-series performance
        // cores while leaving the rest of the machine responsive.
        config.model.num_threads = 4
        config.model.provider = UnsafePointer(cProvider)
        config.max_num_sentences = 1
        config.silence_scale = 0.2

        guard let ttsPointer = withUnsafePointer(to: &config, { SherpaOnnxCreateOfflineTts($0) }) else {
            return nil
        }
        let ttsHandle = TTSHandle(pointer: ttsPointer)
        self.language = language
        self.sampleRate = Int(SherpaOnnxOfflineTtsSampleRate(ttsPointer))
        self.engine = SynthesisEngine(handle: ttsHandle)
    }

    // MARK: - SpeechSynthesizing

    public func speakText(_ text: String, clipID: Int?) async throws {
        try Task.checkCancellation()
        let cleaned = SpokenTextSanitizer.sanitize(text)
        guard !cleaned.isEmpty else { return }
        let preparedText = (language == .bengali)
            ? SpokenTextSanitizer.prepareForBengaliVITS(cleaned)
            : cleaned
        let rawChunks = SpokenTextSanitizer.chunkForSynthesis(preparedText)
        let chunks: [String] = (language == .bengali)
            ? rawChunks.compactMap { chunk in
                let prepared = SpokenTextSanitizer.prepareForBengaliVITS(chunk)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return prepared.isEmpty ? nil : prepared
            }
            : rawChunks
        guard !chunks.isEmpty else { return }

        let generation = playbackGeneration
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            guard generation == playbackGeneration else { throw CancellationError() }

            // When playback is starting from cold (nothing currently playing or
            // queued), the audio output device takes a moment to spin up and would
            // otherwise swallow the first ~100ms of speech — the "cut off at the
            // beginning" problem. Prepend a short silence so the warm-up eats the
            // silence, not the first word. Mid-answer clips don't need it (the device
            // is already running), so they stay gapless.
            let isColdStart = !audioPlayer.isPlaying
            let leadInSilenceSeconds = isColdStart ? 0.18 : 0.0

            guard let wav = await engine.synthesize(chunk, leadInSilenceSeconds: leadInSilenceSeconds) else {
                throw PiperError.synthesisFailed
            }
            try Task.checkCancellation()
            guard generation == playbackGeneration else { throw CancellationError() }
            let chunkClipID = (index == 0) ? clipID : nil
            guard audioPlayer.enqueue(wav: wav, clipID: chunkClipID, leadInSilenceSeconds: leadInSilenceSeconds) else {
                throw PiperError.playbackFailed
            }
        }
    }

    public func stopPlayback() {
        playbackGeneration &+= 1
        audioPlayer.stopPlayback()
    }

    /// One throwaway synthesis to pay the graph's first-run cost up front, so the
    /// user's first real answer speaks without a stutter. It runs through the same
    /// serial engine as everything else, so even if the user triggers a real
    /// request before warm-up finishes, the two syntheses queue instead of racing.
    public func warmUp() {
        let engine = self.engine
        let sampleText: String = (language == .bengali) ? "প্রস্তুত।" : "ready."
        Task.detached(priority: .utility) {
            _ = await engine.synthesize(sampleText)
        }
    }

    // MARK: - Synthesis (serialized, off the main actor)

    /// Owns every call into the sherpa-onnx TTS handle and runs them one at a
    /// time. The underlying VITS/ONNX session is **not** safe for concurrent
    /// `Generate` calls: two overlapping syntheses on a single handle corrupt
    /// each other's inference state and the audio comes out as garbled, nonsense
    /// speech. Because this is an `actor` and `synthesize` has no internal
    /// suspension point, calls are strictly serialized — warm-up, streamed
    /// sentences, and error/onboarding lines can never overlap on the handle, so
    /// the gibberish-audio failure mode is structurally impossible. Synthesis is
    /// CPU-bound but runs on the actor's background executor, never the main
    /// thread.
    private actor SynthesisEngine {
        private let handle: TTSHandle
        init(handle: TTSHandle) { self.handle = handle }
        deinit { SherpaOnnxDestroyOfflineTts(handle.pointer) }

        /// Synthesizes `text` to an in-memory WAV, or nil if generation fails.
        /// `leadInSilenceSeconds` prepends that much silence so a cold audio
        /// device doesn't clip the first word.
        func synthesize(_ text: String, leadInSilenceSeconds: Double = 0) -> Data? {
            var generationConfig = SherpaOnnxGenerationConfig()
            generationConfig.silence_scale = 0.2
            generationConfig.speed = 1.0
            generationConfig.sid = 0

            guard let audio = text.withCString({ cText in
                withUnsafePointer(to: &generationConfig) { configPtr in
                    SherpaOnnxOfflineTtsGenerateWithConfig(handle.pointer, cText, configPtr, nil, nil)
                }
            }) else { return nil }
            defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
            let generated = audio.pointee
            guard let samples = generated.samples, generated.n > 0 else { return nil }
            let sampleRate = Int(generated.sample_rate)
            guard sampleRate > 0 else { return nil }
            let durationSeconds = Double(generated.n) / Double(sampleRate)
            let maxPlausible = SpokenTextSanitizer.maxPlausibleAudioDurationSeconds(for: text)
            if durationSeconds > maxPlausible {
                print("⚠️ Piper runaway audio (\(String(format: "%.1f", durationSeconds))s for \(text.count) chars); rejecting clip.")
                return nil
            }
            if durationSeconds < 0.08 && text.count >= 18 {
                print("⚠️ Piper collapsed audio (\(String(format: "%.2f", durationSeconds))s for \(text.count) chars); rejecting clip.")
                return nil
            }
            let leadInSamples = max(0, Int(leadInSilenceSeconds * Double(sampleRate)))
            return BuddyWAVFileBuilder.buildWAVData(
                fromFloatSamples: samples,
                count: Int(generated.n),
                sampleRate: sampleRate,
                leadInSilenceSamples: leadInSamples
            )
        }
    }

    // MARK: - Locating bundled and optional voices

    private static func locateVoiceDirectory() -> URL? {
        let voiceFile = "en_US-ryan-medium.onnx"
        return SherpaModelLocator.findModel(subpath: "voice") { directory in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(voiceFile).path)
                ? directory
                : nil
        }
    }

    private static func locateBengaliVoiceFiles() -> VoiceModelFiles? {
        SherpaModelLocator.findModel(subpath: "voice-bn") { directory in
            resolveBengaliVoiceFiles(in: directory)
        }
    }

    private static func resolveBengaliVoiceFiles(in directory: URL) -> VoiceModelFiles? {
        let fm = FileManager.default
        let tokensURL = directory.appendingPathComponent("tokens.txt")
        var tokensIsDir: ObjCBool = false
        guard fm.fileExists(atPath: tokensURL.path, isDirectory: &tokensIsDir), !tokensIsDir.boolValue else {
            return nil
        }

        // Prefer model.onnx; otherwise accept the first *.onnx file in the directory.
        guard let modelURL = SherpaModelLocator.preferredOnnxFile(in: directory, preferInt8: false) else {
            return nil
        }

        // Pass espeak-ng-data ONLY when explicitly present inside this Bengali
        // voice directory; character-level models like vits-coqui-bn-custom_female
        // must receive an empty data_dir.
        let candidateDataDir = directory.appendingPathComponent("espeak-ng-data", isDirectory: true)
        var dataDirIsDir: ObjCBool = false
        let dataDirURL: URL? =
            (fm.fileExists(atPath: candidateDataDir.path, isDirectory: &dataDirIsDir) && dataDirIsDir.boolValue)
            ? candidateDataDir
            : nil

        return VoiceModelFiles(modelURL: modelURL, tokensURL: tokensURL, dataDirURL: dataDirURL)
    }

    private static func locateKokoroVoiceFiles() -> KokoroVoiceModelFiles? {
        SherpaModelLocator.findModel(subpath: "voice-kokoro") { directory in
            resolveKokoroVoiceFiles(in: directory)
        }
    }

    private static func resolveKokoroVoiceFiles(in directory: URL) -> KokoroVoiceModelFiles? {
        let fm = FileManager.default

        let voicesURL = directory.appendingPathComponent("voices.bin")
        var voicesIsDir: ObjCBool = false
        guard fm.fileExists(atPath: voicesURL.path, isDirectory: &voicesIsDir), !voicesIsDir.boolValue else {
            return nil
        }

        let tokensURL = directory.appendingPathComponent("tokens.txt")
        var tokensIsDir: ObjCBool = false
        guard fm.fileExists(atPath: tokensURL.path, isDirectory: &tokensIsDir), !tokensIsDir.boolValue else {
            return nil
        }

        let dataDirURL = directory.appendingPathComponent("espeak-ng-data", isDirectory: true)
        var dataDirIsDir: ObjCBool = false
        guard fm.fileExists(atPath: dataDirURL.path, isDirectory: &dataDirIsDir), dataDirIsDir.boolValue else {
            return nil
        }

        guard let modelURL = SherpaModelLocator.preferredOnnxFile(in: directory, preferInt8: false) else {
            return nil
        }

        return KokoroVoiceModelFiles(
            modelURL: modelURL,
            voicesURL: voicesURL,
            tokensURL: tokensURL,
            dataDirURL: dataDirURL
        )
    }

    public enum PiperError: Error { case synthesisFailed, playbackFailed }
}
