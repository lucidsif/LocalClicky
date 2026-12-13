//
//  SpeakerVoiceTracker.swift
//  LocalBrainKit
//
//  Pure, zero-dependency, sub-2 ms voiceprint extractor and two-speaker tracker
//  for Silent Conversational Advocate & Answer Cue. Distinguishes the user
//  ("[You]") from the counterparty ("[Counterparty]") using volume-invariant
//  12-band vocal formant Goertzel timbre + normalized autocorrelation F0 pitch,
//  so Advocate never argues for the counterparty or critiques the user's speech.
//

import Foundation

/// Role attributed to a transcribed live-conversation utterance.
public enum SpeakerRole: String, Codable, Equatable, Sendable {
    case user
    case counterparty
    case unknown

    public var promptTag: String {
        switch self {
        case .user:
            return "You"
        case .counterparty:
            return "Counterparty"
        case .unknown:
            return "Speaker (unverified)"
        }
    }

    public var shortDisplayLabel: String {
        switch self {
        case .user:
            return "You"
        case .counterparty:
            return "Them"
        case .unknown:
            return "Speaker"
        }
    }
}

/// Controls how Silent Advocate attributes incoming audio utterances to speakers.
public enum SpeakerAttributionMode: String, CaseIterable, Codable, Equatable, Sendable {
    case autoFirstIsUser
    case alwaysCounterparty

    public var displayName: String {
        switch self {
        case .autoFirstIsUser:
            return "Auto (1st = You)"
        case .alwaysCounterparty:
            return "All = Them (Solo test)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .autoFirstIsUser:
            return "1st = You"
        case .alwaysCounterparty:
            return "All = Them"
        }
    }

    public var hintText: String {
        switch self {
        case .autoFirstIsUser:
            return "First voice locks as You; your own turns stay context-only so Advocate never argues for the other person."
        case .alwaysCounterparty:
            return "Treats all speech as the other speaker — handy for solo testing or noisy rooms."
        }
    }
}

/// Compact, gain-invariant vocal profile combining a 12-band log-power formant
/// timbre vector with median voiced fundamental frequency (F0 in semitones).
public struct SpeakerVoiceProfile: Codable, Equatable, Sendable {
    public static let formantCenterFrequenciesHz: [Float] = [
        120, 180, 260, 370, 520, 720, 980, 1320, 1780, 2400, 3200, 4200
    ]

    private static let frameSize = 512
    private static let hopSize = 256
    private static let minActiveFrames = 4
    private static let maxActiveFrames = 120
    private static let maxPitchFrames = 40
    private static let activeRMSThreshold: Float = 0.010
    private static let minVoicedPitchFrames = 3
    private static let minAutocorrConfidence: Float = 0.42
    private static let minPitchHz: Float = 70.0
    private static let maxPitchHz: Float = 320.0

    private static let hannWindow: [Float] = {
        let n = frameSize
        let denom = Float(n - 1)
        return (0..<n).map { i in
            0.5 * (1.0 - cosf(2.0 * Float.pi * Float(i) / denom))
        }
    }()

    public let timbreVector: [Float]
    public let pitchSemitones: Float?
    public let activeFrameCount: Int

    public init(
        timbreVector: [Float],
        pitchSemitones: Float?,
        activeFrameCount: Int
    ) {
        self.timbreVector = timbreVector
        self.pitchSemitones = pitchSemitones
        self.activeFrameCount = activeFrameCount
    }

    /// Extracts a volume-invariant voice profile from mono PCM samples.
    /// Returns `nil` if the audio has fewer than 4 active frames above RMS `0.010`
    /// or degenerate zero-variance spectrum.
    public static func extract(
        from samples: [Float],
        sampleRate: Int = 16_000
    ) -> SpeakerVoiceProfile? {
        guard sampleRate > 0, samples.count >= frameSize else { return nil }

        let totalFrames = (samples.count - frameSize) / hopSize + 1
        guard totalFrames >= minActiveFrames else { return nil }

        // 1. Scan active voiced/speech frames (RMS >= 0.010), capped at 120 frames.
        var activeStarts: [Int] = []
        activeStarts.reserveCapacity(min(totalFrames, maxActiveFrames))

        var frameRMSList: [Float] = []
        frameRMSList.reserveCapacity(min(totalFrames, maxActiveFrames))

        let invFrameSize = 1.0 / Float(frameSize)
        var frameIdx = 0
        while frameIdx < totalFrames && activeStarts.count < maxActiveFrames {
            let start = frameIdx * hopSize
            let end = start + frameSize
            var sumSq: Float = 0
            for i in start..<end {
                let s = samples[i]
                sumSq += s * s
            }
            let rms = sqrtf(sumSq * invFrameSize)
            if rms >= activeRMSThreshold {
                activeStarts.append(start)
                frameRMSList.append(rms)
            }
            frameIdx += 1
        }

        let activeCount = activeStarts.count
        guard activeCount >= minActiveFrames else { return nil }

        // 2. Precompute Goertzel coefficients for the 12 log-spaced formant bands.
        let bandCount = formantCenterFrequenciesHz.count
        let twoPiOverSR = (2.0 * Float.pi) / Float(sampleRate)
        let goertzelCoeffs: [Float] = formantCenterFrequenciesHz.map { freq in
            2.0 * cosf(twoPiOverSR * freq)
        }
        let invNSq = 1.0 / Float(frameSize * frameSize)

        var logPowerSum = [Float](repeating: 0, count: bandCount)
        var windowedFrame = [Float](repeating: 0, count: frameSize)

        // 3. Accumulate gain-invariant Goertzel log-power across active frames.
        for idx in 0..<activeCount {
            let start = activeStarts[idx]
            let invRMS = 1.0 / max(frameRMSList[idx], 1e-6)
            for i in 0..<frameSize {
                windowedFrame[i] = samples[start + i] * invRMS * hannWindow[i]
            }

            for b in 0..<bandCount {
                let coeff = goertzelCoeffs[b]
                var s1: Float = 0
                var s2: Float = 0
                for i in 0..<frameSize {
                    let s0 = windowedFrame[i] + coeff * s1 - s2
                    s2 = s1
                    s1 = s0
                }
                let rawPower = s1 * s1 + s2 * s2 - coeff * s1 * s2
                let power = max(Float(0), rawPower) * invNSq
                logPowerSum[b] += logf(power + 1e-8)
            }
        }

        let invActive = 1.0 / Float(activeCount)
        var avgLogPower = [Float](repeating: 0, count: bandCount)
        for b in 0..<bandCount {
            avgLogPower[b] = logPowerSum[b] * invActive
        }

        guard let normalizedTimbre = meanCenterAndNormalize(avgLogPower) else {
            return nil
        }

        // 4. Extract median voiced F0 in semitones via normalized autocorrelation
        //    across up to 40 evenly spaced active frames.
        let pitchSemitones = extractMedianPitchSemitones(
            samples: samples,
            activeStarts: activeStarts,
            sampleRate: sampleRate
        )

        return SpeakerVoiceProfile(
            timbreVector: normalizedTimbre,
            pitchSemitones: pitchSemitones,
            activeFrameCount: activeCount
        )
    }

    /// Merges multiple extracted voice profiles (e.g. multi-sample user voice enrollment)
    /// into a single averaged, mean-centered, L2-normalized voiceprint.
    /// Returns `nil` if no valid 12-band profiles with positive `activeFrameCount` are provided.
    public static func merge(_ profiles: [SpeakerVoiceProfile]) -> SpeakerVoiceProfile? {
        let valid = profiles.filter { $0.timbreVector.count == 12 && $0.activeFrameCount > 0 }
        guard !valid.isEmpty else { return nil }

        var weightedSum = [Float](repeating: 0, count: 12)
        var totalWeight: Float = 0
        var totalFrames = 0
        var pitches: [Float] = []
        pitches.reserveCapacity(valid.count)

        for profile in valid {
            let weight = Float(profile.activeFrameCount)
            totalWeight += weight
            totalFrames += profile.activeFrameCount
            for i in 0..<12 {
                weightedSum[i] += profile.timbreVector[i] * weight
            }
            if let pitch = profile.pitchSemitones {
                pitches.append(pitch)
            }
        }

        guard totalWeight > 0 else { return nil }
        let invWeight = 1.0 / totalWeight
        for i in 0..<12 {
            weightedSum[i] *= invWeight
        }

        guard let normalizedTimbre = meanCenterAndNormalize(weightedSum) else {
            return nil
        }

        let medianPitch: Float?
        if pitches.isEmpty {
            medianPitch = nil
        } else {
            pitches.sort()
            let mid = pitches.count / 2
            if pitches.count % 2 == 1 {
                medianPitch = pitches[mid]
            } else {
                medianPitch = 0.5 * (pitches[mid - 1] + pitches[mid])
            }
        }

        return SpeakerVoiceProfile(
            timbreVector: normalizedTimbre,
            pitchSemitones: medianPitch,
            activeFrameCount: totalFrames
        )
    }

    /// Distance metric combining cosine distance on the 12-band timbre vector
    /// and pitch distance in octaves (semitones / 12) when both profiles carry F0.
    public static func distance(_ lhs: SpeakerVoiceProfile, _ rhs: SpeakerVoiceProfile) -> Float {
        let count = min(lhs.timbreVector.count, rhs.timbreVector.count)
        guard count > 0 else { return 1.0 }

        var dot: Float = 0
        for i in 0..<count {
            dot += lhs.timbreVector[i] * rhs.timbreVector[i]
        }
        let timbreDist = max(Float(0), 1.0 - dot)

        if let p1 = lhs.pitchSemitones, let p2 = rhs.pitchSemitones {
            let pitchDist = min(Float(1.0), abs(p1 - p2) / 12.0)
            return 0.62 * timbreDist + 0.38 * pitchDist
        }
        return timbreDist
    }

    /// Exponential moving average update keeping `timbreVector` mean-centered and unit-norm.
    internal func blended(with incoming: SpeakerVoiceProfile, alpha: Float = 0.18) -> SpeakerVoiceProfile {
        let clampedAlpha = max(Float(0), min(Float(1), alpha))
        let oneMinus = 1.0 - clampedAlpha
        let count = min(timbreVector.count, incoming.timbreVector.count)

        var mixed = [Float](repeating: 0, count: count)
        for i in 0..<count {
            mixed[i] = oneMinus * timbreVector[i] + clampedAlpha * incoming.timbreVector[i]
        }
        let normalizedTimbre = Self.meanCenterAndNormalize(mixed) ?? timbreVector

        let blendedPitch: Float?
        switch (pitchSemitones, incoming.pitchSemitones) {
        case let (pOld?, pNew?):
            blendedPitch = oneMinus * pOld + clampedAlpha * pNew
        case let (pOld?, nil):
            blendedPitch = pOld
        case let (nil, pNew?):
            blendedPitch = pNew
        case (nil, nil):
            blendedPitch = nil
        }

        return SpeakerVoiceProfile(
            timbreVector: normalizedTimbre,
            pitchSemitones: blendedPitch,
            activeFrameCount: activeFrameCount + incoming.activeFrameCount
        )
    }

    // MARK: - Private DSP helpers

    private static func meanCenterAndNormalize(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var sum: Float = 0
        for v in vector { sum += v }
        let mean = sum / Float(vector.count)

        var centered = [Float](repeating: 0, count: vector.count)
        var normSq: Float = 0
        for i in 0..<vector.count {
            let c = vector[i] - mean
            centered[i] = c
            normSq += c * c
        }

        let norm = sqrtf(normSq)
        guard norm > 1e-6 else { return nil }
        let invNorm = 1.0 / norm
        for i in 0..<centered.count {
            centered[i] *= invNorm
        }
        return centered
    }

    private static func extractMedianPitchSemitones(
        samples: [Float],
        activeStarts: [Int],
        sampleRate: Int
    ) -> Float? {
        let minLag = max(1, Int(Float(sampleRate) / maxPitchHz))
        let maxLag = min(frameSize / 2, Int(Float(sampleRate) / minPitchHz))
        guard maxLag > minLag + 2 else { return nil }

        let activeCount = activeStarts.count
        let step = max(1, activeCount / maxPitchFrames)

        var centered = [Float](repeating: 0, count: frameSize)
        var sqPrefix = [Float](repeating: 0, count: frameSize + 1)
        let lagCount = maxLag - minLag + 1
        var correlations = [Float](repeating: 0, count: lagCount)

        var voicedSemitones: [Float] = []
        voicedSemitones.reserveCapacity(min(activeCount, maxPitchFrames))

        let invFrameSize = 1.0 / Float(frameSize)
        var frameCursor = 0
        while frameCursor < activeCount && voicedSemitones.count < maxPitchFrames {
            let start = activeStarts[frameCursor]
            frameCursor += step

            // Remove DC offset and build prefix sum of squares for O(1) denominator per lag.
            var mean: Float = 0
            for i in 0..<frameSize {
                mean += samples[start + i]
            }
            mean *= invFrameSize

            sqPrefix[0] = 0
            for i in 0..<frameSize {
                let c = samples[start + i] - mean
                centered[i] = c
                sqPrefix[i + 1] = sqPrefix[i] + c * c
            }

            let totalEnergy = sqPrefix[frameSize]
            guard totalEnergy > 1e-8 else { continue }

            var maxR: Float = -1.0
            for idx in 0..<lagCount {
                let lag = minLag + idx
                let len = frameSize - lag
                var num: Float = 0
                for i in 0..<len {
                    num += centered[i] * centered[i + lag]
                }
                let denA = sqPrefix[len]
                let denB = totalEnergy - sqPrefix[lag]
                let denom = sqrtf(denA * denB)
                let r: Float = denom > 1e-10 ? (num / denom) : 0
                correlations[idx] = r
                if r > maxR {
                    maxR = r
                }
            }

            guard maxR >= minAutocorrConfidence else { continue }

            // Pick the first local peak (smallest lag = true fundamental, avoiding
            // octave-down subharmonic errors) reaching at least 90% of maxR.
            let peakThreshold = max(minAutocorrConfidence, 0.90 * maxR)
            var chosenIdx: Int? = nil
            for idx in 1..<(lagCount - 1) {
                let r = correlations[idx]
                if r >= peakThreshold && r >= correlations[idx - 1] && r >= correlations[idx + 1] {
                    chosenIdx = idx
                    break
                }
            }
            if chosenIdx == nil {
                // Fallback to global maximum if peak sat on search boundary.
                var bestIdx = 0
                for idx in 1..<lagCount where correlations[idx] > correlations[bestIdx] {
                    bestIdx = idx
                }
                chosenIdx = bestIdx
            }

            if let idx = chosenIdx {
                var refinedLag = Float(minLag + idx)
                if idx > 0 && idx < lagCount - 1 {
                    let y0 = correlations[idx - 1]
                    let y1 = correlations[idx]
                    let y2 = correlations[idx + 1]
                    let denom = (y0 - 2.0 * y1 + y2)
                    if abs(denom) > 1e-6 {
                        let delta = 0.5 * (y0 - y2) / denom
                        if delta > -0.5 && delta < 0.5 {
                            refinedLag += delta
                        }
                    }
                }
                let f0 = Float(sampleRate) / max(refinedLag, 1.0)
                if f0 >= minPitchHz && f0 <= maxPitchHz {
                    let semitones = 12.0 * log2f(f0 / 100.0)
                    voicedSemitones.append(semitones)
                }
            }
        }

        guard voicedSemitones.count >= minVoicedPitchFrames else {
            return nil
        }

        voicedSemitones.sort()
        let mid = voicedSemitones.count / 2
        if voicedSemitones.count % 2 == 1 {
            return voicedSemitones[mid]
        } else {
            return 0.5 * (voicedSemitones[mid - 1] + voicedSemitones[mid])
        }
    }
}

/// Persisted multi-sample user voiceprint created via explicit enrollment.
public struct EnrolledUserVoiceprint: Codable, Equatable, Sendable {
    public let profile: SpeakerVoiceProfile
    public let sampleCount: Int
    public let enrolledAt: Date
    public let version: Int

    public init(
        profile: SpeakerVoiceProfile,
        sampleCount: Int,
        enrolledAt: Date = Date(),
        version: Int = 1
    ) {
        self.profile = profile
        self.sampleCount = sampleCount
        self.enrolledAt = enrolledAt
        self.version = version
    }
}

/// Output of classifying one incoming speech segment against enrolled speaker voices.
public struct SpeakerClassificationResult: Equatable, Sendable {
    public let role: SpeakerRole
    public let justEnrolledUser: Bool
    public let justEnrolledCounterparty: Bool
    public let distanceToUser: Float?
    public let distanceToCounterparty: Float?

    public init(
        role: SpeakerRole,
        justEnrolledUser: Bool = false,
        justEnrolledCounterparty: Bool = false,
        distanceToUser: Float? = nil,
        distanceToCounterparty: Float? = nil
    ) {
        self.role = role
        self.justEnrolledUser = justEnrolledUser
        self.justEnrolledCounterparty = justEnrolledCounterparty
        self.distanceToUser = distanceToUser
        self.distanceToCounterparty = distanceToCounterparty
    }
}

/// Stateful, lightweight two-speaker tracker for a live Silent Advocate session.
/// In `.autoFirstIsUser` mode, the first clear speaker locks as `.user` and any
/// acoustically distinct second voice locks as `.counterparty`, with one-click
/// `swapSpeakers()` correction if the counterparty spoke first.
public struct SpeakerVoiceTracker: Equatable, Sendable {
    public static let enrollmentPrompts: [String] = [
        "Hi, I'm training LocalClicky to recognize my voice in meetings.",
        "When someone makes a claim or asks me a question, stay on my side.",
        "That's all you need — ready for real-time coaching and answer cues."
    ]

    private static let emaAlpha: Float = 0.18
    private static let singleSpeakerSameThreshold: Float = 0.22
    private static let singleSpeakerNewCounterpartyThreshold: Float = 0.30
    private static let dualSpeakerMargin: Float = 0.05
    private static let dualSpeakerUserMaxDistance: Float = 0.34
    private static let dualSpeakerCounterpartyMaxDistance: Float = 0.38

    public var mode: SpeakerAttributionMode
    public private(set) var savedUserVoiceprint: EnrolledUserVoiceprint?
    public private(set) var userProfile: SpeakerVoiceProfile?
    public private(set) var counterpartyProfile: SpeakerVoiceProfile?
    public private(set) var userSampleCount: Int
    public private(set) var counterpartySampleCount: Int

    public init(
        mode: SpeakerAttributionMode = .autoFirstIsUser,
        savedUserVoiceprint: EnrolledUserVoiceprint? = nil
    ) {
        self.mode = mode
        self.savedUserVoiceprint = savedUserVoiceprint
        if let saved = savedUserVoiceprint {
            self.userProfile = saved.profile
            self.userSampleCount = max(1, saved.sampleCount)
        } else {
            self.userProfile = nil
            self.userSampleCount = 0
        }
        self.counterpartyProfile = nil
        self.counterpartySampleCount = 0
    }

    public var isUsingSavedVoiceprint: Bool { savedUserVoiceprint != nil }
    public var hasEnrolledUserVoice: Bool { userProfile != nil }
    public var hasEnrolledCounterpartyVoice: Bool { counterpartyProfile != nil }
    public var canSwapSpeakers: Bool { userProfile != nil || counterpartyProfile != nil }

    /// Loads or clears a persistent user voiceprint.
    /// When a voiceprint is loaded, any active counterparty profile that collides
    /// acoustically (`distance < 0.22`) is cleared; when cleared to `nil`, all
    /// profiles and counts are reset.
    public mutating func loadSavedVoiceprint(_ voiceprint: EnrolledUserVoiceprint?) {
        savedUserVoiceprint = voiceprint
        if let voiceprint {
            userProfile = voiceprint.profile
            userSampleCount = max(1, voiceprint.sampleCount)
            if let other = counterpartyProfile,
               SpeakerVoiceProfile.distance(other, voiceprint.profile) < Self.singleSpeakerSameThreshold {
                counterpartyProfile = nil
                counterpartySampleCount = 0
            }
        } else {
            userProfile = nil
            userSampleCount = 0
            counterpartyProfile = nil
            counterpartySampleCount = 0
        }
    }

    public mutating func classify(
        samples: [Float],
        sampleRate: Int = 16_000
    ) -> SpeakerClassificationResult {
        if mode == .alwaysCounterparty {
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil
            )
        }
        let profile = SpeakerVoiceProfile.extract(from: samples, sampleRate: sampleRate)
        return classify(profile: profile)
    }

    public mutating func classify(profile: SpeakerVoiceProfile?) -> SpeakerClassificationResult {
        if mode == .alwaysCounterparty {
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil
            )
        }

        // Case 1: User voice has not been enrolled yet.
        guard let userProf = userProfile else {
            guard let profile else {
                // First quiet/short utterance before any voiceprint exists follows
                // "first speaker = user" without polluting userProfile.
                if counterpartyProfile == nil {
                    return SpeakerClassificationResult(
                        role: .user,
                        justEnrolledUser: false,
                        justEnrolledCounterparty: false,
                        distanceToUser: nil,
                        distanceToCounterparty: nil
                    )
                }
                return SpeakerClassificationResult(
                    role: .unknown,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: nil,
                    distanceToCounterparty: nil
                )
            }

            // If the user previously swapped speakers when only 1 voice was enrolled,
            // counterpartyProfile is already populated while userProfile is nil.
            if let otherProf = counterpartyProfile {
                let dOther = SpeakerVoiceProfile.distance(profile, otherProf)
                if dOther <= Self.singleSpeakerSameThreshold {
                    counterpartyProfile = otherProf.blended(with: profile, alpha: Self.emaAlpha)
                    counterpartySampleCount += 1
                    return SpeakerClassificationResult(
                        role: .counterparty,
                        justEnrolledUser: false,
                        justEnrolledCounterparty: false,
                        distanceToUser: nil,
                        distanceToCounterparty: dOther
                    )
                }
                userProfile = profile
                userSampleCount = 1
                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: true,
                    justEnrolledCounterparty: false,
                    distanceToUser: nil,
                    distanceToCounterparty: dOther
                )
            }

            userProfile = profile
            userSampleCount = 1
            return SpeakerClassificationResult(
                role: .user,
                justEnrolledUser: true,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil
            )
        }

        // Case 2: User voice is already enrolled.
        guard let profile else {
            return SpeakerClassificationResult(
                role: .unknown,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil
            )
        }

        let dUser = SpeakerVoiceProfile.distance(profile, userProf)

        if let otherProf = counterpartyProfile {
            let dOther = SpeakerVoiceProfile.distance(profile, otherProf)
            if dUser + Self.dualSpeakerMargin < dOther && dUser <= Self.dualSpeakerUserMaxDistance {
                userProfile = userProf.blended(with: profile, alpha: Self.emaAlpha)
                userSampleCount += 1
                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: dOther
                )
            } else if dOther + Self.dualSpeakerMargin < dUser && dOther <= Self.dualSpeakerCounterpartyMaxDistance {
                counterpartyProfile = otherProf.blended(with: profile, alpha: Self.emaAlpha)
                counterpartySampleCount += 1
                return SpeakerClassificationResult(
                    role: .counterparty,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: dOther
                )
            } else {
                return SpeakerClassificationResult(
                    role: .unknown,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: dOther
                )
            }
        } else {
            if dUser <= Self.singleSpeakerSameThreshold {
                userProfile = userProf.blended(with: profile, alpha: Self.emaAlpha)
                userSampleCount += 1
                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: nil
                )
            } else if dUser >= Self.singleSpeakerNewCounterpartyThreshold {
                counterpartyProfile = profile
                counterpartySampleCount = 1
                return SpeakerClassificationResult(
                    role: .counterparty,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: true,
                    distanceToUser: dUser,
                    distanceToCounterparty: nil
                )
            } else {
                return SpeakerClassificationResult(
                    role: .unknown,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: nil
                )
            }
        }
    }

    /// Swaps enrolled user and counterparty profiles and counts (e.g., if the
    /// counterparty happened to speak first in `.autoFirstIsUser` mode).
    public mutating func swapSpeakers() {
        swap(&userProfile, &counterpartyProfile)
        swap(&userSampleCount, &counterpartySampleCount)
    }

    /// Clears session counterparty state and restores any saved user voiceprint
    /// (or clears user state when no saved voiceprint is loaded), preserving `mode`.
    public mutating func reset() {
        counterpartyProfile = nil
        counterpartySampleCount = 0
        if let saved = savedUserVoiceprint {
            userProfile = saved.profile
            userSampleCount = max(1, saved.sampleCount)
        } else {
            userProfile = nil
            userSampleCount = 0
        }
    }
}
