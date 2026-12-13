import Foundation
import XCTest
@testable import LocalBrainKit

final class SpeakerVoiceTrackerTests: XCTestCase {
    // MARK: - Synthetic Voiced Formant Generator

    /// Generates a harmonic voiced speech-like signal shaped by three vocal-tract
    /// formant resonances (Gaussian spectral weighting over integer harmonics of f0).
    private func synthesizeVoicedSpeech(
        f0Hz: Float,
        formantsHz: [Float],
        bandwidthHz: Float = 140.0,
        durationSeconds: Float = 1.2,
        amplitude: Float = 0.5,
        sampleRate: Int = 16_000
    ) -> [Float] {
        let count = Int(durationSeconds * Float(sampleRate))
        var samples = [Float](repeating: 0, count: count)
        let nyquist = Float(sampleRate) * 0.45
        let maxHarmonic = max(1, Int(nyquist / f0Hz))

        // Compute harmonic amplitudes from formant resonance envelopes.
        var harmonicAmps = [Float](repeating: 0, count: maxHarmonic + 1)
        for h in 1...maxHarmonic {
            let freq = Float(h) * f0Hz
            var env: Float = 0.08 / Float(h) // gentle glottal roll-off floor
            for (idx, center) in formantsHz.enumerated() {
                let bw = bandwidthHz * (1.0 + 0.25 * Float(idx))
                let diff = (freq - center) / bw
                let gain: Float = idx == 0 ? 1.0 : (idx == 1 ? 0.72 : 0.48)
                env += gain * expf(-0.5 * diff * diff)
            }
            harmonicAmps[h] = env
        }

        let twoPiOverSR = (2.0 * Float.pi) / Float(sampleRate)
        var maxAbs: Float = 0
        for i in 0..<count {
            let t = Float(i)
            var v: Float = 0
            for h in 1...maxHarmonic {
                let phase = twoPiOverSR * Float(h) * f0Hz * t + Float(h) * 0.37
                v += harmonicAmps[h] * sinf(phase)
            }
            samples[i] = v
            let a = abs(v)
            if a > maxAbs { maxAbs = a }
        }

        if maxAbs > 1e-6 {
            let scale = amplitude / maxAbs
            for i in 0..<count {
                samples[i] *= scale
            }
        }
        return samples
    }

    // MARK: - Enum Metadata

    func testSpeakerRoleAndAttributionModeMetadataAndCodable() throws {
        XCTAssertEqual(SpeakerRole.user.promptTag, "You")
        XCTAssertEqual(SpeakerRole.counterparty.promptTag, "Counterparty")
        XCTAssertEqual(SpeakerRole.unknown.promptTag, "Speaker (unverified)")

        XCTAssertEqual(SpeakerRole.user.shortDisplayLabel, "You")
        XCTAssertEqual(SpeakerRole.counterparty.shortDisplayLabel, "Them")
        XCTAssertEqual(SpeakerRole.unknown.shortDisplayLabel, "Speaker")

        XCTAssertEqual(SpeakerAttributionMode.allCases, [.autoFirstIsUser, .alwaysCounterparty])
        XCTAssertEqual(SpeakerAttributionMode.autoFirstIsUser.rawValue, "autoFirstIsUser")
        XCTAssertEqual(SpeakerAttributionMode.alwaysCounterparty.rawValue, "alwaysCounterparty")
        XCTAssertEqual(SpeakerAttributionMode.autoFirstIsUser.displayName, "Automatic Diarization")
        XCTAssertEqual(SpeakerAttributionMode.alwaysCounterparty.displayName, "Solo Test (All = Them)")
        XCTAssertEqual(SpeakerAttributionMode.autoFirstIsUser.shortLabel, "Auto")
        XCTAssertEqual(SpeakerAttributionMode.alwaysCounterparty.shortLabel, "Solo Test")
        XCTAssertEqual(
            SpeakerAttributionMode.autoFirstIsUser.hintText,
            "Separates your voice (neural voiceprint + Zoom/Meet call audio) from other speakers automatically."
        )
        XCTAssertEqual(
            SpeakerAttributionMode.alwaysCounterparty.hintText,
            "Treats all incoming speech as the other speaker for desk role-play testing."
        )

        for mode in SpeakerAttributionMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(SpeakerAttributionMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
        }

        for source in [AudioCaptureSource.microphone, AudioCaptureSource.systemAudio] {
            let encoded = try JSONEncoder().encode(source)
            let decoded = try JSONDecoder().decode(AudioCaptureSource.self, from: encoded)
            XCTAssertEqual(decoded, source)
        }
    }

    // MARK: - SpeakerVoiceProfile Extraction & Distance

    func testVoiceProfileGainInvarianceSpeakerSeparationAndSilenceRejection() throws {
        // Silence, tiny buffer, and sub-threshold noise return nil
        XCTAssertNil(SpeakerVoiceProfile.extract(from: []))
        XCTAssertNil(SpeakerVoiceProfile.extract(from: [Float](repeating: 0, count: 16_000)))
        XCTAssertNil(SpeakerVoiceProfile.extract(from: [Float](repeating: 0.002, count: 16_000)))
        let quietTone = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.004)
        XCTAssertNil(SpeakerVoiceProfile.extract(from: quietTone))

        // Speaker A (male-like 120 Hz + 500/1500/2500 Hz) at 0.2x vs 0.8x amplitude
        let speakerAQuiet = synthesizeVoicedSpeech(
            f0Hz: 120,
            formantsHz: [500, 1500, 2500],
            amplitude: 0.20
        )
        let speakerALoud = synthesizeVoicedSpeech(
            f0Hz: 120,
            formantsHz: [500, 1500, 2500],
            amplitude: 0.80
        )
        // Speaker B (female-like 225 Hz + 750/2100/3100 Hz)
        let speakerB = synthesizeVoicedSpeech(
            f0Hz: 225,
            formantsHz: [750, 2100, 3100],
            amplitude: 0.50
        )

        let profileAQuiet = try XCTUnwrap(SpeakerVoiceProfile.extract(from: speakerAQuiet))
        let profileALoud = try XCTUnwrap(SpeakerVoiceProfile.extract(from: speakerALoud))
        let profileB = try XCTUnwrap(SpeakerVoiceProfile.extract(from: speakerB))

        // 12 bands, unit L2 norm, mean-centered
        XCTAssertEqual(profileAQuiet.timbreVector.count, 12)
        let meanA = profileAQuiet.timbreVector.reduce(0, +) / Float(profileAQuiet.timbreVector.count)
        let normA = sqrtf(profileAQuiet.timbreVector.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(meanA, 0, accuracy: 1e-4)
        XCTAssertEqual(normA, 1, accuracy: 1e-4)

        // Accurate F0 semitones (120 Hz -> ~3.16 st, 225 Hz -> ~14.04 st)
        let pitchA = try XCTUnwrap(profileAQuiet.pitchSemitones)
        let pitchB = try XCTUnwrap(profileB.pitchSemitones)
        XCTAssertEqual(pitchA, 12.0 * log2f(120.0 / 100.0), accuracy: 0.8)
        XCTAssertEqual(pitchB, 12.0 * log2f(225.0 / 100.0), accuracy: 0.8)

        // Gain invariance: same speaker at 0.2x vs 0.8x has tiny distance (< 0.15)
        let sameSpeakerDist = SpeakerVoiceProfile.distance(profileAQuiet, profileALoud)
        XCTAssertLessThan(sameSpeakerDist, 0.15)

        // Different speaker has strong separation (>= 0.30)
        let differentSpeakerDist = SpeakerVoiceProfile.distance(profileAQuiet, profileB)
        XCTAssertGreaterThanOrEqual(differentSpeakerDist, 0.30)
    }

    // MARK: - Dual-World Automatic Diarization Lifecycle

    func testUntrainedRealWorldRoomNeverBlindlyLocksFirstSpeakerAsUser() {
        let speakerA = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let speakerB = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser)
        XCTAssertFalse(tracker.isSystemAudioActive)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasTrainedNeuralVoiceprint)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertFalse(tracker.canSwapSpeakers)

        // Quiet/empty utterance stays .unknown
        let emptyFirst = tracker.classify(samples: [Float](repeating: 0, count: 8_000))
        XCTAssertEqual(emptyFirst.role, .unknown)
        XCTAssertNil(emptyFirst.clusterLabel)
        XCTAssertFalse(emptyFirst.justEnrolledUser)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)

        // First real speaker in an untrained room NEVER locks as .user!
        let r1 = tracker.classify(samples: speakerA)
        XCTAssertEqual(r1.role, .unknown)
        XCTAssertNil(r1.clusterLabel)
        XCTAssertFalse(r1.justEnrolledUser)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)
        XCTAssertNil(tracker.userProfile)

        // Second speaker also stays .unknown until user trains their voiceprint
        let r2 = tracker.classify(samples: speakerB)
        XCTAssertEqual(r2.role, .unknown)
        XCTAssertNil(r2.clusterLabel)
        XCTAssertNil(tracker.userProfile)
        XCTAssertTrue(tracker.counterpartyClusters.isEmpty)
    }

    func testNeuralVoiceprintHelpersMergeDistanceAndLegacyCodable() throws {
        // l2Normalized & cosineSimilarity edge cases
        XCTAssertNil(SpeakerVoiceProfile.l2Normalized([]))
        XCTAssertNil(SpeakerVoiceProfile.l2Normalized([0, 0, 0, 0]))
        XCTAssertEqual(SpeakerVoiceProfile.cosineSimilarity([], []), 0)
        XCTAssertEqual(SpeakerVoiceProfile.cosineSimilarity([1, 0], [1, 0, 0]), 0)

        let norm = try XCTUnwrap(SpeakerVoiceProfile.l2Normalized([3, 4]))
        XCTAssertEqual(norm[0], 0.6, accuracy: 1e-5)
        XCTAssertEqual(norm[1], 0.8, accuracy: 1e-5)
        XCTAssertEqual(SpeakerVoiceProfile.cosineSimilarity([3, 4], [6, 8]), 1.0, accuracy: 1e-5)
        XCTAssertEqual(SpeakerVoiceProfile.cosineSimilarity([1, 0, 0], [0, 1, 0]), 0.0, accuracy: 1e-5)

        // Quiet clip with neural embedding still constructs a valid neural profile
        let quietSamples = [Float](repeating: 0, count: 2_048)
        let quietNeural = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: quietSamples,
                neuralEmbedding: [2.0, 0.0, 0.0, 0.0],
                neuralModelName: "wespeaker_en_voxceleb_resnet34"
            )
        )
        XCTAssertTrue(quietNeural.hasNeuralEmbedding)
        XCTAssertEqual(quietNeural.timbreVector.count, 12)
        XCTAssertEqual(quietNeural.activeFrameCount, 8)
        XCTAssertEqual(quietNeural.neuralModelName, "wespeaker_en_voxceleb_resnet34")
        XCTAssertEqual(try XCTUnwrap(quietNeural.neuralEmbedding)[0], 1.0, accuracy: 1e-5)

        // Quiet clip without neural embedding returns nil
        XCTAssertNil(SpeakerVoiceProfile.withNeuralEmbedding(from: quietSamples, neuralEmbedding: nil))

        // Weighted merge of neural-only profiles + dimension mismatch ignored
        let n1 = SpeakerVoiceProfile(
            timbreVector: Array(repeating: 0, count: 12),
            pitchSemitones: nil,
            activeFrameCount: 30,
            neuralEmbedding: [1, 0, 0, 0],
            neuralModelName: "wespeaker-v1"
        )
        let n2 = SpeakerVoiceProfile(
            timbreVector: Array(repeating: 0, count: 12),
            pitchSemitones: nil,
            activeFrameCount: 10,
            neuralEmbedding: [0, 1, 0, 0],
            neuralModelName: "wespeaker-v1"
        )
        let mismatchDim = SpeakerVoiceProfile(
            timbreVector: Array(repeating: 0, count: 12),
            pitchSemitones: nil,
            activeFrameCount: 100,
            neuralEmbedding: [0, 0, 1],
            neuralModelName: "other-model"
        )
        let mergedNeural = try XCTUnwrap(SpeakerVoiceProfile.merge([n1, n2, mismatchDim]))
        XCTAssertTrue(mergedNeural.hasNeuralEmbedding)
        XCTAssertEqual(mergedNeural.neuralModelName, "wespeaker-v1")
        XCTAssertEqual(mergedNeural.activeFrameCount, 40)
        let emb = try XCTUnwrap(mergedNeural.neuralEmbedding)
        // Weighted average is (0.75, 0.25, 0, 0), normalized -> (3/sqrt(10), 1/sqrt(10), 0, 0)
        XCTAssertEqual(emb[0], 3.0 / sqrtf(10.0), accuracy: 1e-4)
        XCTAssertEqual(emb[1], 1.0 / sqrtf(10.0), accuracy: 1e-4)

        // Neural cosine distance takes precedence over DSP timbre
        let userSame = SpeakerVoiceProfile(
            timbreVector: Array(repeating: 0, count: 12),
            pitchSemitones: nil,
            activeFrameCount: 20,
            neuralEmbedding: [0.95, 0.31225, 0, 0]
        )
        let otherFar = SpeakerVoiceProfile(
            timbreVector: Array(repeating: 0, count: 12),
            pitchSemitones: nil,
            activeFrameCount: 20,
            neuralEmbedding: [0, 0, 1, 0]
        )
        XCTAssertLessThan(SpeakerVoiceProfile.distance(mergedNeural, userSame), 0.20)
        XCTAssertGreaterThan(SpeakerVoiceProfile.distance(mergedNeural, otherFar), 0.65)

        // Legacy DSP-only JSON without neuralEmbedding / neuralModelName decodes cleanly
        let legacyProfileJSON = """
        {
          "timbreVector": [0.1, -0.1, 0.2, -0.2, 0.3, -0.3, 0.4, -0.4, 0.2, -0.2, 0.1, -0.1],
          "pitchSemitones": 3.5,
          "activeFrameCount": 42
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(SpeakerVoiceProfile.self, from: legacyProfileJSON)
        XCTAssertEqual(decodedLegacy.activeFrameCount, 42)
        XCTAssertEqual(decodedLegacy.pitchSemitones, 3.5)
        XCTAssertNil(decodedLegacy.neuralEmbedding)
        XCTAssertNil(decodedLegacy.neuralModelName)
        XCTAssertFalse(decodedLegacy.hasNeuralEmbedding)
    }

    func testRealWorldRoomTrainedNeuralVoiceprintMultiSpeakerClusteringAndThresholds() throws {
        // Basis vectors in 4D embedding space for crisp cosine distances:
        // User = [1, 0, 0, 0]
        // Same user utterance = [0.94, 0.34, 0, 0] -> cosSim ~ 0.94 -> dist ~ 0.06 (< 0.20)
        // Borderline utterance = [0.52, 0.854, 0, 0] -> cosSim ~ 0.52 -> dist ~ 0.48 (in 0.44..0.52)
        // Counterparty 1 = [0, 1, 0, 0] -> dist = 1.0 (> 0.65)
        // Counterparty 2 = [0, 0, 1, 0] -> dist = 1.0 from both user and CP1
        // Counterparty 3 = [0, 0, 0, 1]
        // Counterparty 4 = [0, -1, 0, 0]
        // Counterparty 5 = [0, 0, -1, 0] (tests 4-cluster cap)
        let userVoice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let userProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: userVoice,
                neuralEmbedding: [1, 0, 0, 0],
                neuralModelName: "wespeaker"
            )
        )
        let saved = EnrolledUserVoiceprint(profile: userProfile, sampleCount: 3)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser, savedUserVoiceprint: saved)
        XCTAssertTrue(tracker.hasTrainedNeuralVoiceprint)
        XCTAssertTrue(tracker.isUsingSavedVoiceprint)

        // 1. Counterparty 1 speaks FIRST -> immediately .counterparty, NEVER locked as .user!
        let cp1First = tracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0, 1, 0, 0],
            neuralModelName: "wespeaker"
        )
        XCTAssertEqual(cp1First.role, .counterparty)
        XCTAssertTrue(cp1First.justEnrolledCounterparty)
        XCTAssertEqual(cp1First.clusterLabel, "Counterparty")
        XCTAssertGreaterThan(try XCTUnwrap(cp1First.distanceToUser), 0.65)
        XCTAssertEqual(tracker.counterpartyClusters.count, 1)

        // 2. User speaks -> .user, and saved voiceprint stays anchored (no drift)
        let userTurn = tracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0.94, 0.34, 0, 0],
            neuralModelName: "wespeaker"
        )
        XCTAssertEqual(userTurn.role, .user)
        XCTAssertNil(userTurn.clusterLabel)
        XCTAssertLessThan(try XCTUnwrap(userTurn.distanceToUser), 0.20)
        XCTAssertEqual(tracker.userProfile, userProfile)
        XCTAssertEqual(tracker.userSampleCount, 4)

        // 3. Borderline (~0.48 distance) -> .unknown
        let borderline = tracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0.52, 0.854, 0, 0],
            neuralModelName: "wespeaker"
        )
        XCTAssertEqual(borderline.role, .unknown)
        XCTAssertNil(borderline.clusterLabel)
        let borderlineDist = try XCTUnwrap(borderline.distanceToUser)
        XCTAssertGreaterThan(borderlineDist, 0.44)
        XCTAssertLessThan(borderlineDist, 0.52)

        // 4. Second distinct Counterparty speaks -> "Counterparty 2"
        let cp2Turn = tracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0, 0, 1, 0],
            neuralModelName: "wespeaker"
        )
        XCTAssertEqual(cp2Turn.role, .counterparty)
        XCTAssertTrue(cp2Turn.justEnrolledCounterparty)
        XCTAssertEqual(cp2Turn.clusterLabel, "Counterparty 2")
        XCTAssertEqual(tracker.counterpartyClusters.count, 2)

        // 5. First Counterparty speaks again -> now labeled "Counterparty 1"
        let cp1Again = tracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0.05, 0.99, 0, 0],
            neuralModelName: "wespeaker"
        )
        XCTAssertEqual(cp1Again.role, .counterparty)
        XCTAssertFalse(cp1Again.justEnrolledCounterparty)
        XCTAssertEqual(cp1Again.clusterLabel, "Counterparty 1")
        XCTAssertEqual(tracker.counterpartyClusters.count, 2)

        // 6. Verify 4-cluster cap
        _ = tracker.classify(source: .microphone, samples: userVoice, neuralEmbedding: [0, 0, 0, 1])
        let cp4 = tracker.classify(source: .microphone, samples: userVoice, neuralEmbedding: [0, -1, 0, 0])
        XCTAssertEqual(cp4.clusterLabel, "Counterparty 4")
        XCTAssertEqual(tracker.counterpartyClusters.count, 4)

        let cp5 = tracker.classify(source: .microphone, samples: userVoice, neuralEmbedding: [0, 0, -1, 0])
        XCTAssertEqual(cp5.role, .counterparty)
        XCTAssertFalse(cp5.justEnrolledCounterparty)
        XCTAssertEqual(tracker.counterpartyClusters.count, 4)

        // 7. reset() clears clusters while restoring saved user voiceprint
        tracker.reset()
        XCTAssertTrue(tracker.counterpartyClusters.isEmpty)
        XCTAssertNil(tracker.counterpartyProfile)
        XCTAssertEqual(tracker.counterpartySampleCount, 0)
        XCTAssertEqual(tracker.userProfile, userProfile)
        XCTAssertEqual(tracker.userSampleCount, 3)
    }

    func testVirtualCallHardwareSeparationAndPhysicalRoomSecondSpeakerDetection() throws {
        let userVoice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let otherVoice = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        // Part A: Untrained user on a Zoom/Meet call (isSystemAudioActive = true)
        var callTracker = SpeakerVoiceTracker(mode: .autoFirstIsUser, isSystemAudioActive: true)
        XCTAssertTrue(callTracker.isSystemAudioActive)

        // System audio is 100% hardware-guaranteed .counterparty (even with empty/nil profile)
        let quietSys = callTracker.classify(source: .systemAudio, profile: nil)
        XCTAssertEqual(quietSys.role, .counterparty)
        XCTAssertEqual(quietSys.clusterLabel, "Counterparty")

        // Remote callers on system audio cluster cleanly
        let remote1 = callTracker.classify(
            source: .systemAudio,
            samples: otherVoice,
            neuralEmbedding: [0, 1, 0, 0]
        )
        XCTAssertEqual(remote1.role, .counterparty)
        XCTAssertEqual(remote1.clusterLabel, "Counterparty")

        let remote2 = callTracker.classify(
            source: .systemAudio,
            samples: otherVoice,
            neuralEmbedding: [0, 0, 1, 0]
        )
        XCTAssertEqual(remote2.role, .counterparty)
        XCTAssertEqual(remote2.clusterLabel, "Counterparty 2")
        XCTAssertEqual(callTracker.counterpartyClusters.count, 2)

        // Microphone on a call automatically classifies as .user even with NO voiceprint trained!
        let micUntrained = callTracker.classify(source: .microphone, samples: userVoice)
        XCTAssertEqual(micUntrained.role, .user)
        XCTAssertNil(micUntrained.clusterLabel)
        XCTAssertNil(callTracker.userProfile)

        // Part B: Trained voiceprint on a call catches a physically present 2nd room speaker on mic!
        let trainedUser = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: userVoice,
                neuralEmbedding: [1, 0, 0, 0],
                neuralModelName: "wespeaker"
            )
        )
        var trainedCallTracker = SpeakerVoiceTracker(
            mode: .autoFirstIsUser,
            savedUserVoiceprint: EnrolledUserVoiceprint(profile: trainedUser, sampleCount: 3),
            isSystemAudioActive: true
        )

        // Even if the remote caller's voice sounded identical to user, .systemAudio is ALWAYS .counterparty
        let sysAlwaysCounterparty = trainedCallTracker.classify(
            source: .systemAudio,
            samples: userVoice,
            neuralEmbedding: [1, 0, 0, 0]
        )
        XCTAssertEqual(sysAlwaysCounterparty.role, .counterparty)

        // User speaking on mic (even slightly off-axis, dist ~ 0.45 < 0.56) stays .user
        let micUser = trainedCallTracker.classify(
            source: .microphone,
            samples: userVoice,
            neuralEmbedding: [0.55, 0.835, 0, 0]
        )
        XCTAssertEqual(micUser.role, .user)

        // Physically present colleague next to the user on mic (dist = 1.0 >= 0.56) -> .counterparty!
        let micRoomOther = trainedCallTracker.classify(
            source: .microphone,
            samples: otherVoice,
            neuralEmbedding: [0, 0, 1, 0]
        )
        XCTAssertEqual(micRoomOther.role, .counterparty)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(micRoomOther.distanceToUser), 0.56)
    }

    func testCallEchoDeduplicatorEnglishBengaliPartialAndExpiry() {
        var dedup = CallEchoDeduplicator()
        XCTAssertEqual(CallEchoDeduplicator.defaultWindowSeconds, 3.0)
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        // Record English remote speaker utterance
        dedup.recordSystemAudioUtterance(
            "We should schedule a blood test before starting any herbal therapy.",
            at: t0
        )

        // 1. Exact normalized match (ignoring case & punctuation) within 3 s -> echo
        XCTAssertTrue(
            dedup.isLikelySystemAudioEcho(
                "we should schedule a blood test before starting any herbal therapy!",
                at: t0.addingTimeInterval(0.8)
            )
        )

        // 2. Partial clipped laptop-speaker echo (>= 60% token overlap) within 3 s -> echo
        XCTAssertTrue(
            dedup.isLikelySystemAudioEcho(
                "blood test before starting herbal therapy",
                at: t0.addingTimeInterval(1.5)
            )
        )

        // 3. Genuine different user reply -> NOT an echo
        XCTAssertFalse(
            dedup.isLikelySystemAudioEcho(
                "Actually I already completed my full lab panel last Tuesday.",
                at: t0.addingTimeInterval(1.8)
            )
        )

        // 4. Single-word non-exact reply -> NOT suppressed
        XCTAssertFalse(
            dedup.isLikelySystemAudioEcho(
                "therapy",
                at: t0.addingTimeInterval(1.9)
            )
        )

        // 5. Bengali exact & partial echo within 3 s -> echo
        let tBn = t0.addingTimeInterval(2.0)
        dedup.recordSystemAudioUtterance(
            "কোনো পরীক্ষা ছাড়া এই ওষুধ শুরু করা ঠিক নয়।",
            at: tBn
        )
        XCTAssertTrue(
            dedup.isLikelySystemAudioEcho(
                "কোনো পরীক্ষা ছাড়া এই ওষুধ শুরু করা ঠিক নয়",
                at: tBn.addingTimeInterval(0.6)
            )
        )
        XCTAssertTrue(
            dedup.isLikelySystemAudioEcho(
                "পরীক্ষা ছাড়া ওষুধ শুরু করা",
                at: tBn.addingTimeInterval(1.2)
            )
        )
        XCTAssertFalse(
            dedup.isLikelySystemAudioEcho(
                "আমি গত সপ্তাহে ডাক্তারের কাছে গিয়েছিলাম।",
                at: tBn.addingTimeInterval(1.4)
            )
        )

        // 6. Expired (> 3 s after tBn) -> NOT an echo
        XCTAssertFalse(
            dedup.isLikelySystemAudioEcho(
                "কোনো পরীক্ষা ছাড়া এই ওষুধ শুরু করা ঠিক নয়",
                at: tBn.addingTimeInterval(3.5)
            )
        )

        // 7. reset() clears active window
        dedup.recordSystemAudioUtterance("Contract renewal is due Friday.", at: tBn.addingTimeInterval(4.0))
        dedup.reset()
        XCTAssertFalse(
            dedup.isLikelySystemAudioEcho("Contract renewal is due Friday.", at: tBn.addingTimeInterval(4.5))
        )
    }

    func testAlwaysCounterpartyModeNeverEnrollsUser() {
        let voice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.5)
        var tracker = SpeakerVoiceTracker(mode: .alwaysCounterparty)

        let r1 = tracker.classify(samples: voice)
        let r2 = tracker.classify(samples: voice)
        XCTAssertEqual(r1.role, .counterparty)
        XCTAssertEqual(r1.clusterLabel, "Counterparty")
        XCTAssertEqual(r2.role, .counterparty)
        XCTAssertFalse(r1.justEnrolledUser)
        XCTAssertFalse(r1.justEnrolledCounterparty)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertFalse(tracker.canSwapSpeakers)
    }

    // MARK: - Brief Compatibility, Session Swap & User-Only Loyalty Prompts

    func testBriefBackwardCompatibleSpeakerModeAndSessionSwapRecordedSpeakers() throws {
        // Legacy AdvocateBrief JSON without "speakerMode" defaults to .autoFirstIsUser
        let legacyBriefJSON = """
        {
          "counterparty": "Doctor",
          "goal": "Safe care",
          "backgroundNotes": "",
          "calloutLanguage": "auto",
          "preset": "medical",
          "mode": "coach"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AdvocateBrief.self, from: legacyBriefJSON)
        XCTAssertEqual(decoded.speakerMode, .autoFirstIsUser)

        // Round-trip with .alwaysCounterparty
        let soloBrief = AdvocateBrief(
            counterparty: "Clinician",
            goal: "Test",
            speakerMode: .alwaysCounterparty
        )
        let data = try JSONEncoder().encode(soloBrief)
        let roundTripped = try JSONDecoder().decode(AdvocateBrief.self, from: data)
        XCTAssertEqual(roundTripped.speakerMode, .alwaysCounterparty)

        // AdvocateTranscriptTurn defaults speakerLabel from speakerRole when omitted
        var state = AdvocateSessionState(brief: decoded)
        state.appendTurn(AdvocateTranscriptTurn(text: "Take penicillin and oxycodone right away.", speakerRole: .user))
        state.appendTurn(AdvocateTranscriptTurn(text: "Wait, why before any diagnosis?", speakerRole: .counterparty))
        state.appendTurn(AdvocateTranscriptTurn(text: "Background murmur", speakerRole: .unknown))

        XCTAssertEqual(state.rollingTurns[0].speakerLabel, "You")
        XCTAssertEqual(state.rollingTurns[1].speakerLabel, "Counterparty")
        XCTAssertEqual(state.rollingTurns[2].speakerLabel, "speaker")

        // Swapping flips .user <-> .counterparty and updates speakerLabel, leaving .unknown intact
        state.swapRecordedSpeakers()
        XCTAssertEqual(state.rollingTurns[0].speakerRole, .counterparty)
        XCTAssertEqual(state.rollingTurns[0].speakerLabel, "Counterparty")
        XCTAssertEqual(state.rollingTurns[1].speakerRole, .user)
        XCTAssertEqual(state.rollingTurns[1].speakerLabel, "You")
        XCTAssertEqual(state.rollingTurns[2].speakerRole, .unknown)
        XCTAssertEqual(state.rollingTurns[2].speakerLabel, "speaker")
    }

    func testPromptBuildersIncludeUserOnlyLoyaltyRuleAndLatestSpeakerTag() {
        var state = AdvocateSessionState(
            brief: AdvocateBrief(counterparty: "Clinician", goal: "Safe care", mode: .hybrid)
        )
        state.appendTurn(AdvocateTranscriptTurn(text: "Hi, I have a mild sore throat.", speakerRole: .user))

        let coachCounterparty = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "Let's start oxycodone and penicillin today.",
            latestSpeaker: .counterparty
        )
        XCTAssertTrue(coachCounterparty[0].content.contains("USER-ONLY LOYALTY RULE"))
        XCTAssertTrue(coachCounterparty[0].content.contains("EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty]"))
        XCTAssertTrue(coachCounterparty[0].content.contains("NEVER critique, push back on, or suggest questions against [You] or [Our Side · ...]"))
        XCTAssertTrue(coachCounterparty[1].content.contains("[You] Hi, I have a mild sore throat."))
        XCTAssertTrue(coachCounterparty[1].content.contains("LATEST UTTERANCE [Counterparty]:"))

        let coachCustomAlly = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "We already tried rest and hydration.",
            latestSpeaker: .user,
            latestSpeakerLabel: "Our Side · Wife"
        )
        XCTAssertTrue(coachCustomAlly[1].content.contains("LATEST UTTERANCE [Our Side · Wife]:"))

        let coachUnknown = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "Why would you prescribe that before tests?",
            latestSpeaker: .unknown
        )
        XCTAssertTrue(coachUnknown[1].content.contains("LATEST UTTERANCE [Speaker (unverified)]:"))

        let cueCounterparty = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "What years were you at Acme?",
            personalFacts: "Acme Corp: 2021–2024",
            latestSpeaker: .counterparty,
            latestSpeakerLabel: "Counterparty 2"
        )
        XCTAssertTrue(cueCounterparty[0].content.contains("USER-ONLY LOYALTY RULE"))
        XCTAssertTrue(cueCounterparty[0].content.contains("EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty]"))
        XCTAssertTrue(cueCounterparty[1].content.contains("LATEST UTTERANCE [Counterparty 2]:"))

        let cueUser = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "Can you explain the side effects?",
            latestSpeaker: .user
        )
        XCTAssertTrue(cueUser[1].content.contains("LATEST UTTERANCE [You]:"))
    }

    // MARK: - Multi-Sample Persistent User Voice Enrollment

    func testSpeakerVoiceProfileMergeAndCodable() throws {
        // Empty and invalid profiles return nil
        XCTAssertNil(SpeakerVoiceProfile.merge([]))
        XCTAssertNil(SpeakerVoiceProfile.merge([
            SpeakerVoiceProfile(timbreVector: [1, 2, 3], pitchSemitones: 4.0, activeFrameCount: 20),
            SpeakerVoiceProfile(timbreVector: [Float](repeating: 0.1, count: 12), pitchSemitones: 4.0, activeFrameCount: 0)
        ]))

        // Weighted merge of synthetic multi-sample user recordings + invalid entry filtered out
        let sample1 = synthesizeVoicedSpeech(f0Hz: 118, formantsHz: [490, 1480, 2480], amplitude: 0.35)
        let sample2 = synthesizeVoicedSpeech(f0Hz: 121, formantsHz: [505, 1510, 2510], amplitude: 0.55)
        let sample3 = synthesizeVoicedSpeech(f0Hz: 124, formantsHz: [515, 1530, 2520], amplitude: 0.70)
        let counterpartySample = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        let p1 = try XCTUnwrap(SpeakerVoiceProfile.extract(from: sample1))
        let p2 = try XCTUnwrap(SpeakerVoiceProfile.extract(from: sample2))
        let p3 = try XCTUnwrap(SpeakerVoiceProfile.extract(from: sample3))
        let pOther = try XCTUnwrap(SpeakerVoiceProfile.extract(from: counterpartySample))
        let invalid = SpeakerVoiceProfile(timbreVector: [0, 1], pitchSemitones: 99, activeFrameCount: 50)

        let merged = try XCTUnwrap(SpeakerVoiceProfile.merge([p1, invalid, p2, p3]))
        XCTAssertEqual(merged.timbreVector.count, 12)
        XCTAssertEqual(merged.activeFrameCount, p1.activeFrameCount + p2.activeFrameCount + p3.activeFrameCount)

        let mean = merged.timbreVector.reduce(0, +) / Float(merged.timbreVector.count)
        let norm = sqrtf(merged.timbreVector.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(mean, 0, accuracy: 1e-4)
        XCTAssertEqual(norm, 1, accuracy: 1e-4)

        // Median pitch of the 3 valid profiles
        let sortedPitches = [p1.pitchSemitones, p2.pitchSemitones, p3.pitchSemitones].compactMap { $0 }.sorted()
        XCTAssertEqual(try XCTUnwrap(merged.pitchSemitones), sortedPitches[1], accuracy: 1e-4)

        // Merged profile stays close to user samples and far from counterparty
        XCTAssertLessThan(SpeakerVoiceProfile.distance(merged, p1), 0.15)
        XCTAssertGreaterThanOrEqual(SpeakerVoiceProfile.distance(merged, pOther), 0.30)

        // Even-count median pitch & nil-pitch handling
        let evenMerged = try XCTUnwrap(SpeakerVoiceProfile.merge([
            SpeakerVoiceProfile(timbreVector: p1.timbreVector, pitchSemitones: 2.0, activeFrameCount: 10),
            SpeakerVoiceProfile(timbreVector: p2.timbreVector, pitchSemitones: 6.0, activeFrameCount: 30),
            SpeakerVoiceProfile(timbreVector: p3.timbreVector, pitchSemitones: nil, activeFrameCount: 10)
        ]))
        XCTAssertEqual(try XCTUnwrap(evenMerged.pitchSemitones), 4.0, accuracy: 1e-4)
        XCTAssertEqual(evenMerged.activeFrameCount, 50)

        let noPitchMerged = try XCTUnwrap(SpeakerVoiceProfile.merge([
            SpeakerVoiceProfile(timbreVector: p1.timbreVector, pitchSemitones: nil, activeFrameCount: 10)
        ]))
        XCTAssertNil(noPitchMerged.pitchSemitones)

        // EnrolledUserVoiceprint Codable round-trip
        let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
        let enrolled = EnrolledUserVoiceprint(profile: merged, sampleCount: 3, enrolledAt: fixedDate, version: 1)
        let encoded = try JSONEncoder().encode(enrolled)
        let decoded = try JSONDecoder().decode(EnrolledUserVoiceprint.self, from: encoded)
        XCTAssertEqual(decoded, enrolled)
    }

    func testSpeakerVoiceTrackerSavedVoiceprintPreloadsClassifiesCounterpartyFirstAndSurvivesReset() throws {
        XCTAssertEqual(SpeakerVoiceTracker.enrollmentPrompts.count, 3)
        XCTAssertEqual(
            SpeakerVoiceTracker.enrollmentPrompts[0],
            "Hi, I'm training LocalClicky to recognize my voice in meetings."
        )

        let userVoice1 = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let userVoice2 = synthesizeVoicedSpeech(f0Hz: 122, formantsHz: [510, 1515, 2490], amplitude: 0.65)
        let otherVoice = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        let userProf1 = try XCTUnwrap(SpeakerVoiceProfile.extract(from: userVoice1))
        let userProf2 = try XCTUnwrap(SpeakerVoiceProfile.extract(from: userVoice2))
        let mergedUser = try XCTUnwrap(SpeakerVoiceProfile.merge([userProf1, userProf2]))
        let saved = EnrolledUserVoiceprint(profile: mergedUser, sampleCount: 3)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser, savedUserVoiceprint: saved)
        XCTAssertTrue(tracker.isUsingSavedVoiceprint)
        XCTAssertTrue(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertEqual(tracker.userProfile, mergedUser)
        XCTAssertEqual(tracker.userSampleCount, 3)

        // Counterparty speaks FIRST — immediately recognized as .counterparty, NOT .user!
        let first = tracker.classify(samples: otherVoice)
        XCTAssertEqual(first.role, .counterparty)
        XCTAssertTrue(first.justEnrolledCounterparty)
        XCTAssertFalse(first.justEnrolledUser)
        XCTAssertEqual(tracker.counterpartySampleCount, 1)

        // Enrolled user speaks next — recognized as .user
        let second = tracker.classify(samples: userVoice2)
        XCTAssertEqual(second.role, .user)
        XCTAssertFalse(second.justEnrolledUser)
        XCTAssertEqual(tracker.userSampleCount, 4)

        // reset() clears counterparty and restores saved user voiceprint
        tracker.reset()
        XCTAssertTrue(tracker.isUsingSavedVoiceprint)
        XCTAssertEqual(tracker.userProfile, mergedUser)
        XCTAssertEqual(tracker.userSampleCount, 3)
        XCTAssertNil(tracker.counterpartyProfile)
        XCTAssertEqual(tracker.counterpartySampleCount, 0)

        // loadSavedVoiceprint clears a colliding counterparty profile (< 0.22)
        _ = tracker.classify(samples: otherVoice)
        XCTAssertNotNil(tracker.counterpartyProfile)
        let otherProfile = try XCTUnwrap(SpeakerVoiceProfile.extract(from: otherVoice))
        let collidingSaved = EnrolledUserVoiceprint(profile: otherProfile, sampleCount: 2)
        tracker.loadSavedVoiceprint(collidingSaved)
        XCTAssertEqual(tracker.userProfile, otherProfile)
        XCTAssertEqual(tracker.userSampleCount, 2)
        XCTAssertNil(tracker.counterpartyProfile)
        XCTAssertEqual(tracker.counterpartySampleCount, 0)

        // loadSavedVoiceprint(nil) clears everything cleanly
        tracker.loadSavedVoiceprint(nil)
        XCTAssertFalse(tracker.isUsingSavedVoiceprint)
        XCTAssertNil(tracker.savedUserVoiceprint)
        XCTAssertNil(tracker.userProfile)
        XCTAssertNil(tracker.counterpartyProfile)
        XCTAssertEqual(tracker.userSampleCount, 0)
        XCTAssertEqual(tracker.counterpartySampleCount, 0)
    }

    // MARK: - TASK-60: Multi-Member "Our Side" Voice Profiles (You + Allies)

    func testEnrolledAllyVoiceprintCodableDefaultsAndMigration() throws {
        let voice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let profile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: voice,
                neuralEmbedding: [1, 0, 0, 0],
                neuralModelName: "campplus"
            )
        )
        let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)

        // Trim & empty defaults
        let primaryBlank = EnrolledAllyVoiceprint(
            name: "   ",
            profile: profile,
            sampleCount: 3,
            enrolledAt: fixedDate,
            isPrimaryUser: true
        )
        XCTAssertEqual(primaryBlank.name, "Me")
        XCTAssertEqual(primaryBlank.promptLabel, "You")
        XCTAssertEqual(primaryBlank.shortDisplayLabel, "You")

        let partnerBlank = EnrolledAllyVoiceprint(
            name: "\n\t ",
            profile: profile,
            sampleCount: 3,
            enrolledAt: fixedDate,
            isPrimaryUser: false
        )
        XCTAssertEqual(partnerBlank.name, "Partner")
        XCTAssertEqual(partnerBlank.promptLabel, "Our Side · Partner")
        XCTAssertEqual(partnerBlank.shortDisplayLabel, "Partner")

        // Named ally Codable round-trip
        let wife = EnrolledAllyVoiceprint(
            name: "  Wife  ",
            profile: profile,
            sampleCount: 3,
            enrolledAt: fixedDate,
            version: 1,
            isPrimaryUser: false
        )
        XCTAssertEqual(wife.name, "Wife")
        XCTAssertEqual(wife.promptLabel, "Our Side · Wife")
        XCTAssertEqual(wife.shortDisplayLabel, "Wife")

        let encoded = try JSONEncoder().encode(wife)
        let decoded = try JSONDecoder().decode(EnrolledAllyVoiceprint.self, from: encoded)
        XCTAssertEqual(decoded, wife)

        // Legacy EnrolledUserVoiceprint migration
        let legacy = EnrolledUserVoiceprint(profile: profile, sampleCount: 4, enrolledAt: fixedDate, version: 2)
        let migrated = legacy.toAllyVoiceprint()
        XCTAssertEqual(migrated.name, "Me")
        XCTAssertTrue(migrated.isPrimaryUser)
        XCTAssertEqual(migrated.profile, profile)
        XCTAssertEqual(migrated.sampleCount, 4)
        XCTAssertEqual(migrated.enrolledAt, fixedDate)
        XCTAssertEqual(migrated.version, 2)
        XCTAssertEqual(migrated.promptLabel, "You")
        XCTAssertEqual(migrated.shortDisplayLabel, "You")

        // Enrollment prompts helper
        XCTAssertEqual(
            SpeakerVoiceTracker.enrollmentPrompts(for: "Me", isPrimaryUser: true),
            SpeakerVoiceTracker.enrollmentPrompts
        )
        let allyPrompts = SpeakerVoiceTracker.enrollmentPrompts(for: "Wife", isPrimaryUser: false)
        XCTAssertEqual(allyPrompts.count, 3)
        XCTAssertTrue(allyPrompts[0].contains("Wife"))
        XCTAssertTrue(allyPrompts[0].contains("our side"))
    }

    func testMultiAllyRoomDiarizationMeWifeAndExternalCounterparty() throws {
        let maleVoice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let femaleVoice = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        let meProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: maleVoice,
                neuralEmbedding: [1, 0, 0, 0],
                neuralModelName: "campplus"
            )
        )
        let wifeProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: femaleVoice,
                neuralEmbedding: [0, 1, 0, 0],
                neuralModelName: "campplus"
            )
        )

        let me = EnrolledAllyVoiceprint(name: "Me", profile: meProfile, sampleCount: 3, isPrimaryUser: true)
        let wife = EnrolledAllyVoiceprint(name: "Wife", profile: wifeProfile, sampleCount: 3, isPrimaryUser: false)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser, enrolledAllies: [me, wife])
        XCTAssertEqual(tracker.enrolledAllyCount, 2)
        XCTAssertTrue(tracker.isUsingSavedVoiceprint)
        XCTAssertTrue(tracker.hasTrainedNeuralVoiceprint)
        XCTAssertTrue(tracker.hasEnrolledUserVoice)

        // 1. Me speaks -> .user with primary labels
        let meTurn = tracker.classify(
            source: .microphone,
            samples: maleVoice,
            neuralEmbedding: [0.96, 0.28, 0, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(meTurn.role, .user)
        XCTAssertEqual(meTurn.matchedAllyID, me.id)
        XCTAssertEqual(meTurn.matchedAllyName, "Me")
        XCTAssertEqual(meTurn.matchedAllyPromptLabel, "You")
        XCTAssertEqual(meTurn.matchedAllyShortLabel, "You")
        XCTAssertNil(meTurn.clusterLabel)

        // 2. Wife speaks -> .user with Our Side · Wife labels!
        let wifeTurn = tracker.classify(
            source: .microphone,
            samples: femaleVoice,
            neuralEmbedding: [0.15, 0.988, 0, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(wifeTurn.role, .user)
        XCTAssertEqual(wifeTurn.matchedAllyID, wife.id)
        XCTAssertEqual(wifeTurn.matchedAllyName, "Wife")
        XCTAssertEqual(wifeTurn.matchedAllyPromptLabel, "Our Side · Wife")
        XCTAssertEqual(wifeTurn.matchedAllyShortLabel, "Wife")
        XCTAssertNil(wifeTurn.clusterLabel)

        // 3. External agent speaks -> .counterparty ("Counterparty")
        let agentTurn = tracker.classify(
            source: .microphone,
            samples: maleVoice,
            neuralEmbedding: [0, 0, 1, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(agentTurn.role, .counterparty)
        XCTAssertEqual(agentTurn.clusterLabel, "Counterparty")
        XCTAssertNil(agentTurn.matchedAllyID)
        XCTAssertNil(agentTurn.matchedAllyName)
        XCTAssertTrue(agentTurn.justEnrolledCounterparty)

        // 4. reset() preserves enrolled allies while clearing counterparty clusters
        tracker.reset()
        XCTAssertEqual(tracker.enrolledAllyCount, 2)
        XCTAssertTrue(tracker.counterpartyClusters.isEmpty)
        XCTAssertEqual(tracker.userProfile, meProfile)

        // 5. Enforces maxEnrolledAllies cap (6)
        let manyAllies = (0..<8).map { idx in
            EnrolledAllyVoiceprint(
                name: "Ally \(idx + 1)",
                profile: meProfile,
                sampleCount: 3,
                isPrimaryUser: idx == 0
            )
        }
        tracker.loadEnrolledAllies(manyAllies)
        XCTAssertEqual(tracker.enrolledAllyCount, SpeakerVoiceTracker.maxEnrolledAllies)
    }

    func testMultiAllyVirtualCallDiarizationSystemAudioAndMicRoomThirdParty() throws {
        let maleVoice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let femaleVoice = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.50)

        let meProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: maleVoice,
                neuralEmbedding: [1, 0, 0, 0],
                neuralModelName: "campplus"
            )
        )
        let wifeProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(
                from: femaleVoice,
                neuralEmbedding: [0, 1, 0, 0],
                neuralModelName: "campplus"
            )
        )
        let me = EnrolledAllyVoiceprint(name: "Me", profile: meProfile, sampleCount: 3, isPrimaryUser: true)
        let wife = EnrolledAllyVoiceprint(name: "Wife", profile: wifeProfile, sampleCount: 3, isPrimaryUser: false)

        var tracker = SpeakerVoiceTracker(
            mode: .autoFirstIsUser,
            enrolledAllies: [me, wife],
            isSystemAudioActive: true
        )

        // Mic with Wife -> .user ("Wife" / "Our Side · Wife")
        let micWife = tracker.classify(
            source: .microphone,
            samples: femaleVoice,
            neuralEmbedding: [0.1, 0.995, 0, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(micWife.role, .user)
        XCTAssertEqual(micWife.matchedAllyID, wife.id)
        XCTAssertEqual(micWife.matchedAllyName, "Wife")
        XCTAssertEqual(micWife.matchedAllyPromptLabel, "Our Side · Wife")
        XCTAssertEqual(micWife.matchedAllyShortLabel, "Wife")

        // Mic with un-enrolled 3rd person physically in the room -> .counterparty!
        let micStranger = tracker.classify(
            source: .microphone,
            samples: maleVoice,
            neuralEmbedding: [0, 0, 1, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(micStranger.role, .counterparty)
        XCTAssertEqual(micStranger.clusterLabel, "Counterparty")
        XCTAssertNil(micStranger.matchedAllyID)

        // System audio is ALWAYS .counterparty (even if voice resembles an enrolled ally)
        let sysCaller = tracker.classify(
            source: .systemAudio,
            samples: femaleVoice,
            neuralEmbedding: [0, 1, 0, 0],
            neuralModelName: "campplus"
        )
        XCTAssertEqual(sysCaller.role, .counterparty)
        XCTAssertNil(sysCaller.matchedAllyID)
    }

    func testLoadEnrolledAlliesPrunesCollidingCounterpartyClusters() throws {
        let voice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.45)
        let meProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(from: voice, neuralEmbedding: [1, 0, 0, 0], neuralModelName: "campplus")
        )
        let wifeProfile = try XCTUnwrap(
            SpeakerVoiceProfile.withNeuralEmbedding(from: voice, neuralEmbedding: [0, 1, 0, 0], neuralModelName: "campplus")
        )

        let me = EnrolledAllyVoiceprint(name: "Me", profile: meProfile, sampleCount: 3, isPrimaryUser: true)
        let wife = EnrolledAllyVoiceprint(name: "Wife", profile: wifeProfile, sampleCount: 3, isPrimaryUser: false)

        // Start with only Me enrolled; Wife and an external rep both get clustered as counterparties.
        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser, enrolledAllies: [me])
        let beforeEnrollWife = tracker.classify(source: .microphone, samples: voice, neuralEmbedding: [0, 1, 0, 0])
        let beforeEnrollRep = tracker.classify(source: .microphone, samples: voice, neuralEmbedding: [0, 0, 1, 0])
        XCTAssertEqual(beforeEnrollWife.role, .counterparty)
        XCTAssertEqual(beforeEnrollRep.role, .counterparty)
        XCTAssertEqual(tracker.counterpartyClusters.count, 2)

        // Now enroll Wife too -> Wife's colliding cluster is pruned while external rep's cluster survives!
        tracker.loadEnrolledAllies([me, wife])
        XCTAssertEqual(tracker.enrolledAllyCount, 2)
        XCTAssertEqual(tracker.counterpartyClusters.count, 1)
        XCTAssertNotNil(tracker.counterpartyProfile)

        // Verify Wife now classifies as .user
        let afterEnrollWife = tracker.classify(source: .microphone, samples: voice, neuralEmbedding: [0, 1, 0, 0])
        XCTAssertEqual(afterEnrollWife.role, .user)
        XCTAssertEqual(afterEnrollWife.matchedAllyName, "Wife")
    }
}
