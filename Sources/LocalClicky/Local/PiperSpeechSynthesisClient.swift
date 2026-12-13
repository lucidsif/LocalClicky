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

import AVFoundation
import CSherpaOnnx
import Foundation
import LocalBrainKit

@MainActor
final class PiperSpeechSynthesisClient: NSObject, SpeechSynthesizing, AVAudioPlayerDelegate {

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

    let language: SpokenLanguage

    /// Opaque `const SherpaOnnxOfflineTts *`. Wrapped so it can cross to the
    /// synthesis background task; owned by `SynthesisEngine` so it is never
    /// freed while `SherpaOnnxOfflineTtsGenerateWithConfig` is running.
    private struct TTSHandle: @unchecked Sendable { let pointer: OpaquePointer }
    private let sampleRate: Int

    /// All synthesis goes through this one actor so calls into the shared TTS
    /// handle are strictly serialized — see `SynthesisEngine` for why that
    /// matters.
    private let engine: SynthesisEngine

    /// WAV clips waiting to play, so successive sentences (streamed from the
    /// model) speak back-to-back without overlapping.
    private struct QueuedClip {
        let wav: Data
        let id: Int?
        /// Silence at the front of the clip, so the first word is heard this
        /// long after the clip starts.
        let leadInSilenceSeconds: Double
    }
    private var clipQueue: [QueuedClip] = []
    private var player: AVAudioPlayer?
    private(set) var isPlaying = false
    /// Bumped on every `stopPlayback()` so an in-flight synthesis from a
    /// cancelled turn is discarded instead of playing after Escape / barge-in.
    private var playbackGeneration: UInt64 = 0
    /// Called when a clip queued with an id starts playing (see SpeechSynthesizing).
    var onClipStart: (@MainActor (SpeechClipStart) -> Void)?

    /// Returns nil if the bundled English voice can't be found or the model won't load,
    /// so the coordinator can fall back to the Apple voice. (A factory rather
    /// than a failable `init()` to avoid colliding with `NSObject.init()`.)
    static func make() -> PiperSpeechSynthesisClient? {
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
    static var isKokoroEnglishInstalled: Bool {
        locateKokoroVoiceFiles() != nil
    }

    /// Loads the optional on-device Kokoro-82M English voice placed under
    /// `sherpa/voice-kokoro`, or returns nil if not installed or unable to load.
    static func makeKokoroEnglish() -> PiperSpeechSynthesisClient? {
        guard let files = locateKokoroVoiceFiles() else { return nil }
        return PiperSpeechSynthesisClient(kokoroFiles: files)
    }

    /// True if an optional on-device Bengali VITS model (`sherpa/voice-bn`) is
    /// present on disk in any of the searched locations.
    static var isBengaliModelInstalled: Bool {
        locateBengaliVoiceFiles() != nil
    }

    /// Loads the optional on-device Bengali neural VITS voice
    /// (`vits-coqui-bn-custom_female` or another VITS `.onnx` + `tokens.txt`
    /// placed under `sherpa/voice-bn`), or returns nil if not installed or
    /// unable to load.
    static func makeBengali() -> PiperSpeechSynthesisClient? {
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
        super.init()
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
        // Slightly tighter stochastic variance than Piper's raw defaults (0.667 / 0.8)
        // reduces duration-predictor glitches while keeping voices natural-sounding.
        config.model.vits.noise_scale = 0.55
        config.model.vits.noise_scale_w = 0.60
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
        super.init()
    }

    // MARK: - SpeechSynthesizing

    func speakText(_ text: String, clipID: Int?) async throws {
        try Task.checkCancellation()
        let chunks = SpokenTextSanitizer.chunkForSynthesis(text)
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
            let isColdStart = (player == nil && clipQueue.isEmpty)
            let leadInSilenceSeconds = isColdStart ? 0.18 : 0.0

            guard let wav = await engine.synthesize(chunk, leadInSilenceSeconds: leadInSilenceSeconds) else {
                throw PiperError.synthesisFailed
            }
            try Task.checkCancellation()
            guard generation == playbackGeneration else { throw CancellationError() }
            let chunkClipID = (index == 0) ? clipID : nil
            guard enqueue(QueuedClip(wav: wav, id: chunkClipID, leadInSilenceSeconds: leadInSilenceSeconds)) else {
                throw PiperError.playbackFailed
            }
        }
    }

    func stopPlayback() {
        playbackGeneration &+= 1
        clipQueue.removeAll()
        player?.stop()
        player = nil
        isPlaying = false
    }

    /// One throwaway synthesis to pay the graph's first-run cost up front, so the
    /// user's first real answer speaks without a stutter. It runs through the same
    /// serial engine as everything else, so even if the user triggers a real
    /// request before warm-up finishes, the two syntheses queue instead of racing.
    func warmUp() {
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
            let leadInSamples = max(0, Int(leadInSilenceSeconds * Double(sampleRate)))
            return PiperSpeechSynthesisClient.makeWAVData(
                samples: samples, count: Int(generated.n),
                sampleRate: sampleRate, leadInSilenceSamples: leadInSamples)
        }
    }

    /// Wraps mono float32 samples in [-1, 1] as a 16-bit PCM WAV so AVAudioPlayer
    /// can play them straight from memory (no temp file).
    private nonisolated static func makeWAVData(samples: UnsafePointer<Float>, count: Int, sampleRate: Int,
                                                leadInSilenceSamples: Int = 0) -> Data {
        let channels = 1, bitsPerSample = 16
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * blockAlign
        let leadIn = max(0, leadInSilenceSamples)
        let totalSamples = count + leadIn
        let dataSize = totalSamples * blockAlign

        var data = Data(capacity: 44 + dataSize)
        func putString(_ s: String) { data.append(contentsOf: s.utf8) }
        func putU32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func putU16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }

        putString("RIFF"); putU32(UInt32(36 + dataSize)); putString("WAVE")
        putString("fmt "); putU32(16); putU16(1); putU16(UInt16(channels))
        putU32(UInt32(sampleRate)); putU32(UInt32(byteRate))
        putU16(UInt16(blockAlign)); putU16(UInt16(bitsPerSample))
        putString("data"); putU32(UInt32(dataSize))

        var pcm = [Int16](repeating: 0, count: totalSamples)   // leading entries stay 0 (silence)
        for i in 0..<count {
            let sample = samples[i]
            let clamped = sample.isFinite ? max(-1.0, min(1.0, sample)) : 0.0
            pcm[leadIn + i] = Int16(clamped * 32767.0)
        }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    // MARK: - Playback queue

    private func enqueue(_ clip: QueuedClip) -> Bool {
        clipQueue.append(clip)
        isPlaying = true
        startNextIfIdle()
        return true
    }

    /// Starts the next queued clip *only when nothing is currently the active
    /// player*. Advancement between clips is otherwise driven solely by the
    /// finish-delegate (guarded by player identity). This is what prevents the
    /// cut-off bug: when a freshly-synthesized clip was enqueued in the gap
    /// between a clip finishing and its delegate running, the old code could start
    /// the next clip *and then* have the stale delegate nil out that
    /// now-current-and-playing player — silencing it mid-sentence. Keying every
    /// transition off `player == nil` + the delegate's identity check makes each
    /// clip play to completion before the next begins.
    private func startNextIfIdle() {
        guard player == nil else { return }
        guard !clipQueue.isEmpty else {
            isPlaying = false
            return
        }
        let clip = clipQueue.removeFirst()
        do {
            let newPlayer = try AVAudioPlayer(data: clip.wav)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            isPlaying = true
            // If playback can't actually start, the finish-delegate never fires,
            // so isPlaying would stay true forever — wedging the transient-hide
            // loop and anything that waits on isPlaying. Drop the clip and move on.
            if newPlayer.play() {
                // The clip is playing now. Whoever queued it with an id hears
                // about it here, once, and never for a clip dropped above or
                // below.
                if let id = clip.id {
                    onClipStart?(SpeechClipStart(id: id, audibleIn: clip.leadInSilenceSeconds))
                }
            } else {
                player = nil
                startNextIfIdle()
            }
        } catch {
            // Skip the bad clip and keep going rather than getting stuck.
            startNextIfIdle()
        }
    }

    // Delegate callbacks arrive off the main actor — hop back before touching state.
    nonisolated func audioPlayerDidFinishPlaying(_ finishedPlayer: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            // Only advance when the player that finished is still the active one;
            // a stale callback from an already-superseded clip must not nil out
            // (and thus silence) the clip currently playing.
            guard self.player === finishedPlayer else { return }
            self.player = nil
            self.startNextIfIdle()
        }
    }

    // MARK: - Locating bundled and optional voices

    private static func locateVoiceDirectory() -> URL? {
        let voiceFile = "en_US-ryan-medium.onnx"

        // 1) Inside LocalClicky.app: Contents/Resources/sherpa/voice
        if let resources = Bundle.main.resourceURL {
            let bundled = resources.appendingPathComponent("sherpa/voice", isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent(voiceFile).path) {
                return bundled
            }
        }

        // 2) Development (`swift run`): walk up from the executable to the repo
        //    root and look in vendor/sherpa/voice.
        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = directory else { break }
            let candidate = current.appendingPathComponent("vendor/sherpa/voice", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(voiceFile).path) {
                return candidate
            }
            directory = current.deletingLastPathComponent()
        }
        return nil
    }

    private static func locateBengaliVoiceFiles() -> VoiceModelFiles? {
        var searchRoots: [URL] = []

        // 1) Inside LocalClicky.app: Contents/Resources/sherpa/voice-bn
        if let resources = Bundle.main.resourceURL {
            searchRoots.append(resources.appendingPathComponent("sherpa/voice-bn", isDirectory: true))
        }

        // 2) User Application Support: ~/Library/Application Support/LocalClicky/sherpa/voice-bn
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            searchRoots.append(appSupport.appendingPathComponent("LocalClicky/sherpa/voice-bn", isDirectory: true))
        }

        // 3) Development (`swift run`): walk up from the executable to the repo
        //    root and look in vendor/sherpa/voice-bn.
        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = directory else { break }
            searchRoots.append(current.appendingPathComponent("vendor/sherpa/voice-bn", isDirectory: true))
            directory = current.deletingLastPathComponent()
        }

        let fm = FileManager.default
        for root in searchRoots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            if let direct = resolveBengaliVoiceFiles(in: root) {
                return direct
            }
            // Also check one subdirectory level deep (e.g. voice-bn/vits-coqui-bn-custom_female/).
            if let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let subdirs = children
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for subdir in subdirs {
                    if let nested = resolveBengaliVoiceFiles(in: subdir) {
                        return nested
                    }
                }
            }
        }
        return nil
    }

    private static func resolveBengaliVoiceFiles(in directory: URL) -> VoiceModelFiles? {
        let fm = FileManager.default
        let tokensURL = directory.appendingPathComponent("tokens.txt")
        var tokensIsDir: ObjCBool = false
        guard fm.fileExists(atPath: tokensURL.path, isDirectory: &tokensIsDir), !tokensIsDir.boolValue else {
            return nil
        }

        // Prefer model.onnx; otherwise accept the first *.onnx file in the directory.
        let preferredModel = directory.appendingPathComponent("model.onnx")
        var preferredIsDir: ObjCBool = false
        let modelURL: URL
        if fm.fileExists(atPath: preferredModel.path, isDirectory: &preferredIsDir), !preferredIsDir.boolValue {
            modelURL = preferredModel
        } else if let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let onnxFiles = entries
                .filter {
                    $0.pathExtension.lowercased() == "onnx"
                        && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let firstModel = onnxFiles.first else { return nil }
            modelURL = firstModel
        } else {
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
        var searchRoots: [URL] = []

        // 1) Inside LocalClicky.app: Contents/Resources/sherpa/voice-kokoro
        if let resources = Bundle.main.resourceURL {
            searchRoots.append(resources.appendingPathComponent("sherpa/voice-kokoro", isDirectory: true))
        }

        // 2) User Application Support: ~/Library/Application Support/LocalClicky/sherpa/voice-kokoro
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            searchRoots.append(appSupport.appendingPathComponent("LocalClicky/sherpa/voice-kokoro", isDirectory: true))
        }

        // 3) Development (`swift run`): walk up from the executable to the repo
        //    root and look in vendor/sherpa/voice-kokoro.
        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = directory else { break }
            searchRoots.append(current.appendingPathComponent("vendor/sherpa/voice-kokoro", isDirectory: true))
            directory = current.deletingLastPathComponent()
        }

        let fm = FileManager.default
        for root in searchRoots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            if let direct = resolveKokoroVoiceFiles(in: root) {
                return direct
            }
            // Also check one subdirectory level deep (e.g. voice-kokoro/kokoro-en-v0_19/).
            if let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let subdirs = children
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for subdir in subdirs {
                    if let nested = resolveKokoroVoiceFiles(in: subdir) {
                        return nested
                    }
                }
            }
        }
        return nil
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

        let preferredModel = directory.appendingPathComponent("model.onnx")
        var preferredIsDir: ObjCBool = false
        let modelURL: URL
        if fm.fileExists(atPath: preferredModel.path, isDirectory: &preferredIsDir), !preferredIsDir.boolValue {
            modelURL = preferredModel
        } else if let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let onnxFiles = entries
                .filter {
                    $0.pathExtension.lowercased() == "onnx"
                        && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let firstModel = onnxFiles.first else { return nil }
            modelURL = firstModel
        } else {
            return nil
        }

        return KokoroVoiceModelFiles(
            modelURL: modelURL,
            voicesURL: voicesURL,
            tokensURL: tokensURL,
            dataDirURL: dataDirURL
        )
    }

    enum PiperError: Error { case synthesisFailed, playbackFailed }
}
