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
        XCTAssertEqual(SpeakerAttributionMode.autoFirstIsUser.displayName, "Auto (1st = You)")
        XCTAssertEqual(SpeakerAttributionMode.alwaysCounterparty.displayName, "All = Them (Solo test)")
        XCTAssertEqual(SpeakerAttributionMode.autoFirstIsUser.shortLabel, "1st = You")
        XCTAssertEqual(SpeakerAttributionMode.alwaysCounterparty.shortLabel, "All = Them")
        XCTAssertFalse(SpeakerAttributionMode.autoFirstIsUser.hintText.isEmpty)
        XCTAssertFalse(SpeakerAttributionMode.alwaysCounterparty.hintText.isEmpty)

        for mode in SpeakerAttributionMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(SpeakerAttributionMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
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

    // MARK: - SpeakerVoiceTracker Lifecycle

    func testSpeakerVoiceTrackerEnrollAlternateSwapAndResetLifecycle() {
        let speakerA1 = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.25)
        let speakerA2 = synthesizeVoicedSpeech(f0Hz: 123, formantsHz: [510, 1520, 2480], amplitude: 0.75)
        let speakerB1 = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.45)
        let speakerB2 = synthesizeVoicedSpeech(f0Hz: 220, formantsHz: [740, 2080, 3120], amplitude: 0.65)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertFalse(tracker.canSwapSpeakers)

        // Quiet/empty first utterance follows "1st = You" without polluting userProfile
        let emptyFirst = tracker.classify(samples: [Float](repeating: 0, count: 8_000))
        XCTAssertEqual(emptyFirst.role, .user)
        XCTAssertFalse(emptyFirst.justEnrolledUser)
        XCTAssertFalse(tracker.hasEnrolledUserVoice)

        // 1. First real speaker auto-enrolls as .user
        let r1 = tracker.classify(samples: speakerA1)
        XCTAssertEqual(r1.role, .user)
        XCTAssertTrue(r1.justEnrolledUser)
        XCTAssertFalse(r1.justEnrolledCounterparty)
        XCTAssertTrue(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertTrue(tracker.canSwapSpeakers)
        XCTAssertEqual(tracker.userSampleCount, 1)

        // Same speaker at louder volume stays .user and increments sample count
        let r2 = tracker.classify(samples: speakerA2)
        XCTAssertEqual(r2.role, .user)
        XCTAssertFalse(r2.justEnrolledUser)
        XCTAssertEqual(tracker.userSampleCount, 2)

        // 2. Second distinct speaker enrolls as .counterparty
        let r3 = tracker.classify(samples: speakerB1)
        XCTAssertEqual(r3.role, .counterparty)
        XCTAssertFalse(r3.justEnrolledUser)
        XCTAssertTrue(r3.justEnrolledCounterparty)
        XCTAssertTrue(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertEqual(tracker.counterpartySampleCount, 1)

        // 3. Subsequent alternating turns classify cleanly
        let r4 = tracker.classify(samples: speakerA1)
        XCTAssertEqual(r4.role, .user)
        XCTAssertEqual(tracker.userSampleCount, 3)

        let r5 = tracker.classify(samples: speakerB2)
        XCTAssertEqual(r5.role, .counterparty)
        XCTAssertEqual(tracker.counterpartySampleCount, 2)

        // 4. swapSpeakers() flips user <-> counterparty profiles & counts
        let prevUser = tracker.userProfile
        let prevOther = tracker.counterpartyProfile
        tracker.swapSpeakers()
        XCTAssertEqual(tracker.userProfile, prevOther)
        XCTAssertEqual(tracker.counterpartyProfile, prevUser)
        XCTAssertEqual(tracker.userSampleCount, 2)
        XCTAssertEqual(tracker.counterpartySampleCount, 3)

        // After swap, Speaker B is now .user and Speaker A is .counterparty!
        XCTAssertEqual(tracker.classify(samples: speakerB1).role, .user)
        XCTAssertEqual(tracker.classify(samples: speakerA1).role, .counterparty)

        // 5. reset() clears profiles and counts while preserving mode
        tracker.reset()
        XCTAssertFalse(tracker.hasEnrolledUserVoice)
        XCTAssertFalse(tracker.hasEnrolledCounterpartyVoice)
        XCTAssertFalse(tracker.canSwapSpeakers)
        XCTAssertEqual(tracker.userSampleCount, 0)
        XCTAssertEqual(tracker.counterpartySampleCount, 0)
        XCTAssertEqual(tracker.mode, .autoFirstIsUser)
    }

    func testSwapSpeakersWhenOnlyOneSpeakerEnrolledMovesToCounterpartyAndEnrollsNextVoiceAsUser() {
        let counterpartyVoice = synthesizeVoicedSpeech(f0Hz: 225, formantsHz: [750, 2100, 3100], amplitude: 0.5)
        let userVoice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.5)

        var tracker = SpeakerVoiceTracker(mode: .autoFirstIsUser)

        // Counterparty accidentally spoke first and got enrolled as user
        let first = tracker.classify(samples: counterpartyVoice)
        XCTAssertEqual(first.role, .user)
        XCTAssertTrue(first.justEnrolledUser)

        // User clicks Swap -> moves voice to counterpartyProfile and clears userProfile
        tracker.swapSpeakers()
        XCTAssertNil(tracker.userProfile)
        XCTAssertNotNil(tracker.counterpartyProfile)
        XCTAssertEqual(tracker.userSampleCount, 0)
        XCTAssertEqual(tracker.counterpartySampleCount, 1)

        // If counterparty speaks again before user speaks, stays .counterparty
        let stillCounterparty = tracker.classify(samples: counterpartyVoice)
        XCTAssertEqual(stillCounterparty.role, .counterparty)
        XCTAssertNil(tracker.userProfile)

        // When user speaks next, enrolls cleanly as .user!
        let userTurn = tracker.classify(samples: userVoice)
        XCTAssertEqual(userTurn.role, .user)
        XCTAssertTrue(userTurn.justEnrolledUser)
        XCTAssertNotNil(tracker.userProfile)
        XCTAssertEqual(tracker.userSampleCount, 1)
    }

    func testAlwaysCounterpartyModeNeverEnrollsUser() {
        let voice = synthesizeVoicedSpeech(f0Hz: 120, formantsHz: [500, 1500, 2500], amplitude: 0.5)
        var tracker = SpeakerVoiceTracker(mode: .alwaysCounterparty)

        let r1 = tracker.classify(samples: voice)
        let r2 = tracker.classify(samples: voice)
        XCTAssertEqual(r1.role, .counterparty)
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
        XCTAssertTrue(coachCounterparty[0].content.contains("EXCLUSIVELY for the USER (`[You]`)"))
        XCTAssertTrue(coachCounterparty[0].content.contains("NEVER critique, push back on, or suggest questions against `[You]`"))
        XCTAssertTrue(coachCounterparty[1].content.contains("[You] Hi, I have a mild sore throat."))
        XCTAssertTrue(coachCounterparty[1].content.contains("LATEST UTTERANCE [Counterparty]:"))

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
            latestSpeaker: .counterparty
        )
        XCTAssertTrue(cueCounterparty[0].content.contains("USER-ONLY LOYALTY RULE"))
        XCTAssertTrue(cueCounterparty[0].content.contains("EXCLUSIVELY for the USER (`[You]`)"))
        XCTAssertTrue(cueCounterparty[1].content.contains("LATEST UTTERANCE [Counterparty]:"))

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
}
