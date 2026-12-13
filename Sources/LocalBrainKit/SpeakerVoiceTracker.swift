//
//  SpeakerVoiceTracker.swift
//  LocalBrainKit
//
//  Pure, zero-dependency, dual-world automatic speaker diarization core for
//  Silent Conversational Advocate & Answer Cue:
//    - Real-world room: neural speaker embedding (with DSP 12-band Goertzel
//      formant + F0 pitch fallback) voiceprint verification + multi-speaker
//      counterparty clustering (up to 4 distinct speakers), with zero blind
//      "1st = You" heuristic locks.
//    - Virtual calls: hardware audio channel separation (.systemAudio vs
//      .microphone) plus laptop-speaker echo deduplication.
//

import Foundation

/// Hardware audio source for an incoming speech segment.
public enum AudioCaptureSource: String, Codable, Equatable, Sendable {
    case microphone
    case systemAudio
}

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
            return "Automatic Diarization"
        case .alwaysCounterparty:
            return "Solo Test (All = Them)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .autoFirstIsUser:
            return "Auto"
        case .alwaysCounterparty:
            return "Solo Test"
        }
    }

    public var hintText: String {
        switch self {
        case .autoFirstIsUser:
            return "Separates your voice (neural voiceprint + Zoom/Meet call audio) from other speakers automatically."
        case .alwaysCounterparty:
            return "Treats all incoming speech as the other speaker for desk role-play testing."
        }
    }
}

/// Compact, gain-invariant vocal profile combining a 12-band log-power formant
/// timbre vector, median voiced fundamental frequency (F0 in semitones), and
/// optional L2-normalized neural speaker embedding.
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
    public let neuralEmbedding: [Float]?
    public let neuralModelName: String?

    public var hasNeuralEmbedding: Bool {
        !(neuralEmbedding?.isEmpty ?? true)
    }

    public init(
        timbreVector: [Float],
        pitchSemitones: Float?,
        activeFrameCount: Int,
        neuralEmbedding: [Float]? = nil,
        neuralModelName: String? = nil
    ) {
        self.timbreVector = timbreVector
        self.pitchSemitones = pitchSemitones
        self.activeFrameCount = activeFrameCount
        self.neuralEmbedding = neuralEmbedding
        self.neuralModelName = neuralModelName
    }

    enum CodingKeys: String, CodingKey {
        case timbreVector
        case pitchSemitones
        case activeFrameCount
        case neuralEmbedding
        case neuralModelName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.timbreVector = try container.decode([Float].self, forKey: .timbreVector)
        self.pitchSemitones = try container.decodeIfPresent(Float.self, forKey: .pitchSemitones)
        self.activeFrameCount = try container.decode(Int.self, forKey: .activeFrameCount)
        self.neuralEmbedding = try container.decodeIfPresent([Float].self, forKey: .neuralEmbedding)
        self.neuralModelName = try container.decodeIfPresent(String.self, forKey: .neuralModelName)
    }

    /// Returns a unit-length L2-normalized copy of `vector`, or `nil` if empty or norm <= `1e-6`.
    public static func l2Normalized(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var normSq: Float = 0
        for v in vector {
            guard v.isFinite else { return nil }
            normSq += v * v
        }
        guard normSq.isFinite else { return nil }
        let norm = sqrtf(normSq)
        guard norm > 1e-6 else { return nil }
        let invNorm = 1.0 / norm
        return vector.map { $0 * invNorm }
    }

    /// Cosine similarity between two equal-dimension non-empty vectors (0 on mismatch or zero norm).
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard !lhs.isEmpty, lhs.count == rhs.count,
              let normA = l2Normalized(lhs),
              let normB = l2Normalized(rhs) else {
            return 0
        }
        var dot: Float = 0
        for i in 0..<normA.count {
            dot += normA[i] * normB[i]
        }
        return max(Float(-1), min(Float(1), dot))
    }

    /// Extracts DSP features and attaches an optional L2-normalized neural speaker embedding.
    /// Even if DSP extraction returns `nil` (e.g. a quiet/short clip), a valid neural embedding
    /// still yields a usable `SpeakerVoiceProfile`.
    public static func withNeuralEmbedding(
        from samples: [Float],
        sampleRate: Int = 16_000,
        neuralEmbedding: [Float]?,
        neuralModelName: String? = nil
    ) -> SpeakerVoiceProfile? {
        let dsp = extract(from: samples, sampleRate: sampleRate)
        let normalized = neuralEmbedding.flatMap { l2Normalized($0) }

        if let dsp {
            return SpeakerVoiceProfile(
                timbreVector: dsp.timbreVector,
                pitchSemitones: dsp.pitchSemitones,
                activeFrameCount: dsp.activeFrameCount,
                neuralEmbedding: normalized,
                neuralModelName: normalized != nil ? neuralModelName : nil
            )
        }

        if let normalized {
            return SpeakerVoiceProfile(
                timbreVector: Array(repeating: 0, count: 12),
                pitchSemitones: nil,
                activeFrameCount: max(1, samples.count / 256),
                neuralEmbedding: normalized,
                neuralModelName: neuralModelName
            )
        }

        return nil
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
    /// into a single averaged, normalized voiceprint combining DSP timbre/pitch and
    /// optional `activeFrameCount`-weighted L2-normalized neural speaker embeddings.
    /// Handles DSP-only, neural-only, and combined profiles cleanly.
    public static func merge(_ profiles: [SpeakerVoiceProfile]) -> SpeakerVoiceProfile? {
        guard !profiles.isEmpty else { return nil }

        // 1. Collect valid DSP profiles (12-band non-degenerate timbre, positive activeFrameCount).
        var validDSPIndices: [Int] = []
        validDSPIndices.reserveCapacity(profiles.count)
        for (idx, profile) in profiles.enumerated() {
            if profile.timbreVector.count == 12,
               profile.activeFrameCount > 0,
               meanCenterAndNormalize(profile.timbreVector) != nil {
                validDSPIndices.append(idx)
            }
        }

        var normalizedTimbre: [Float]? = nil
        if !validDSPIndices.isEmpty {
            var weightedSum = [Float](repeating: 0, count: 12)
            var totalWeight: Float = 0
            for idx in validDSPIndices {
                let profile = profiles[idx]
                let weight = Float(profile.activeFrameCount)
                totalWeight += weight
                for i in 0..<12 {
                    weightedSum[i] += profile.timbreVector[i] * weight
                }
            }
            if totalWeight > 0 {
                let invWeight = 1.0 / totalWeight
                for i in 0..<12 {
                    weightedSum[i] *= invWeight
                }
                normalizedTimbre = meanCenterAndNormalize(weightedSum)
            }
        }

        // 2. Collect profiles carrying a valid non-empty neural embedding matching the first dimension.
        var neuralItems: [(index: Int, embedding: [Float])] = []
        neuralItems.reserveCapacity(profiles.count)
        var targetNeuralDim: Int? = nil
        var mergedModelName: String? = nil

        for (idx, profile) in profiles.enumerated() {
            guard let raw = profile.neuralEmbedding,
                  let normalized = l2Normalized(raw) else {
                continue
            }
            if let dim = targetNeuralDim {
                guard normalized.count == dim else { continue }
            } else {
                targetNeuralDim = normalized.count
            }
            neuralItems.append((idx, normalized))
            if mergedModelName == nil, let name = profile.neuralModelName, !name.isEmpty {
                mergedModelName = name
            }
        }

        var mergedNeural: [Float]? = nil
        if let dim = targetNeuralDim, !neuralItems.isEmpty {
            var weightedNeural = [Float](repeating: 0, count: dim)
            var neuralWeightSum: Float = 0
            for item in neuralItems {
                let weight = Float(max(1, profiles[item.index].activeFrameCount))
                neuralWeightSum += weight
                for i in 0..<dim {
                    weightedNeural[i] += item.embedding[i] * weight
                }
            }
            if neuralWeightSum > 0 {
                let inv = 1.0 / neuralWeightSum
                for i in 0..<dim {
                    weightedNeural[i] *= inv
                }
                mergedNeural = l2Normalized(weightedNeural)
            }
        }

        // Must have at least valid DSP timbre OR a valid merged neural embedding.
        guard normalizedTimbre != nil || mergedNeural != nil else {
            return nil
        }

        var contributingIndices = Set<Int>()
        if normalizedTimbre != nil {
            contributingIndices.formUnion(validDSPIndices)
        }
        if mergedNeural != nil {
            for item in neuralItems {
                contributingIndices.insert(item.index)
            }
        }

        var totalFrames = 0
        var pitches: [Float] = []
        pitches.reserveCapacity(contributingIndices.count)
        for idx in contributingIndices.sorted() {
            let profile = profiles[idx]
            totalFrames += max(1, profile.activeFrameCount)
            if let pitch = profile.pitchSemitones {
                pitches.append(pitch)
            }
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
            timbreVector: normalizedTimbre ?? Array(repeating: 0, count: 12),
            pitchSemitones: medianPitch,
            activeFrameCount: totalFrames,
            neuralEmbedding: mergedNeural,
            neuralModelName: mergedNeural != nil ? mergedModelName : nil
        )
    }

    /// Distance metric: uses pure neural cosine distance (`max(0, 1 - cosSim)`) when both
    /// profiles carry matching-dimension non-empty neural embeddings; otherwise falls back to
    /// DSP 12-band timbre cosine distance + pitch distance in octaves.
    public static func distance(_ lhs: SpeakerVoiceProfile, _ rhs: SpeakerVoiceProfile) -> Float {
        if let e1 = lhs.neuralEmbedding,
           let e2 = rhs.neuralEmbedding,
           !e1.isEmpty,
           e1.count == e2.count {
            return max(Float(0), 1.0 - cosineSimilarity(e1, e2))
        }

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

    /// Exponential moving average update keeping `timbreVector` mean-centered/unit-norm
    /// and `neuralEmbedding` L2-normalized.
    internal func blended(with incoming: SpeakerVoiceProfile, alpha: Float = 0.18) -> SpeakerVoiceProfile {
        let clampedAlpha = max(Float(0), min(Float(1), alpha))
        let oneMinus = 1.0 - clampedAlpha

        let hasSelfTimbre = Self.meanCenterAndNormalize(timbreVector) != nil
        let hasIncomingTimbre = Self.meanCenterAndNormalize(incoming.timbreVector) != nil

        let normalizedTimbre: [Float]
        if hasSelfTimbre && hasIncomingTimbre {
            let count = min(timbreVector.count, incoming.timbreVector.count)
            var mixed = [Float](repeating: 0, count: count)
            for i in 0..<count {
                mixed[i] = oneMinus * timbreVector[i] + clampedAlpha * incoming.timbreVector[i]
            }
            normalizedTimbre = Self.meanCenterAndNormalize(mixed) ?? timbreVector
        } else if hasIncomingTimbre {
            normalizedTimbre = incoming.timbreVector
        } else {
            normalizedTimbre = timbreVector
        }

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

        let blendedNeural: [Float]?
        let blendedModelName: String?
        if let eOld = neuralEmbedding,
           let eNew = incoming.neuralEmbedding,
           !eOld.isEmpty,
           eOld.count == eNew.count {
            var mixed = [Float](repeating: 0, count: eOld.count)
            for i in 0..<eOld.count {
                mixed[i] = oneMinus * eOld[i] + clampedAlpha * eNew[i]
            }
            blendedNeural = Self.l2Normalized(mixed) ?? eOld
            blendedModelName = neuralModelName ?? incoming.neuralModelName
        } else if let eOld = neuralEmbedding, !eOld.isEmpty {
            blendedNeural = eOld
            blendedModelName = neuralModelName
        } else if let eNew = incoming.neuralEmbedding, let normNew = Self.l2Normalized(eNew) {
            blendedNeural = normNew
            blendedModelName = incoming.neuralModelName
        } else {
            blendedNeural = nil
            blendedModelName = nil
        }

        return SpeakerVoiceProfile(
            timbreVector: normalizedTimbre,
            pitchSemitones: blendedPitch,
            activeFrameCount: activeFrameCount + incoming.activeFrameCount,
            neuralEmbedding: blendedNeural,
            neuralModelName: blendedModelName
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

    public func toAllyVoiceprint(name: String = "Me", isPrimaryUser: Bool = true) -> EnrolledAllyVoiceprint {
        EnrolledAllyVoiceprint(
            name: name,
            profile: profile,
            sampleCount: sampleCount,
            enrolledAt: enrolledAt,
            version: version,
            isPrimaryUser: isPrimaryUser
        )
    }
}

/// Persisted multi-sample voiceprint for one member on "Our Side"
/// (primary user or a trusted ally such as a spouse/partner/teammate).
public struct EnrolledAllyVoiceprint: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public let profile: SpeakerVoiceProfile
    public let sampleCount: Int
    public let enrolledAt: Date
    public let version: Int
    public var isPrimaryUser: Bool

    public var promptLabel: String {
        isPrimaryUser ? "You" : "Our Side · \(name)"
    }

    public var shortDisplayLabel: String {
        isPrimaryUser ? "You" : name
    }

    public init(
        id: UUID = UUID(),
        name: String,
        profile: SpeakerVoiceProfile,
        sampleCount: Int,
        enrolledAt: Date = Date(),
        version: Int = 1,
        isPrimaryUser: Bool = false
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = trimmed.isEmpty ? (isPrimaryUser ? "Me" : "Partner") : trimmed
        self.profile = profile
        self.sampleCount = sampleCount
        self.enrolledAt = enrolledAt
        self.version = version
        self.isPrimaryUser = isPrimaryUser
    }
}

/// Output of classifying one incoming speech segment against enrolled speaker voices.
public struct SpeakerClassificationResult: Equatable, Sendable {
    public let role: SpeakerRole
    public let justEnrolledUser: Bool
    public let justEnrolledCounterparty: Bool
    public let distanceToUser: Float?
    public let distanceToCounterparty: Float?
    public let clusterLabel: String?
    public let matchedAllyID: UUID?
    public let matchedAllyName: String?
    public let matchedAllyPromptLabel: String?
    public let matchedAllyShortLabel: String?

    public init(
        role: SpeakerRole,
        justEnrolledUser: Bool = false,
        justEnrolledCounterparty: Bool = false,
        distanceToUser: Float? = nil,
        distanceToCounterparty: Float? = nil,
        clusterLabel: String? = nil,
        matchedAllyID: UUID? = nil,
        matchedAllyName: String? = nil,
        matchedAllyPromptLabel: String? = nil,
        matchedAllyShortLabel: String? = nil
    ) {
        self.role = role
        self.justEnrolledUser = justEnrolledUser
        self.justEnrolledCounterparty = justEnrolledCounterparty
        self.distanceToUser = distanceToUser
        self.distanceToCounterparty = distanceToCounterparty
        self.clusterLabel = clusterLabel
        self.matchedAllyID = matchedAllyID
        self.matchedAllyName = matchedAllyName
        self.matchedAllyPromptLabel = matchedAllyPromptLabel
        self.matchedAllyShortLabel = matchedAllyShortLabel
    }
}

/// Stateful, dual-world automatic speaker diarization tracker for a live Silent Advocate session.
///
/// - **Virtual calls (`isSystemAudioActive == true`)**: Hardware channel separation guarantees
///   `.systemAudio` is always `.counterparty` (clustering multiple remote callers up to 4) and
///   `.microphone` is `.user` unless enrolled "Our Side" voiceprint(s) clearly identify a different
///   person physically speaking in the room.
/// - **Real-world room (`isSystemAudioActive == false`)**: Verifies speakers against all enrolled
///   "Our Side" voiceprints (primary user + trusted allies, via neural embedding cosine distance
///   falling back to DSP timbre/pitch) and clusters distinct counterparties up to 4. Never applies
///   a blind "1st = You" heuristic lock when untrained; returns `.unknown` so the User-Only Loyalty
///   Rule stays safe.
public struct SpeakerVoiceTracker: Equatable, Sendable {
    public static let maxEnrolledAllies = 6

    public static let enrollmentPrompts: [String] = [
        "Hi, I'm training LocalClicky to recognize my voice in meetings.",
        "When someone makes a claim or asks me a question, stay on my side.",
        "That's all you need — ready for real-time coaching and answer cues."
    ]

    public static func enrollmentPrompts(for allyName: String, isPrimaryUser: Bool) -> [String] {
        if isPrimaryUser {
            return Self.enrollmentPrompts
        }
        let cleaned = allyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleaned.isEmpty ? "your partner" : cleaned
        return [
            "Hi, I'm \(displayName), training LocalClicky to recognize my voice on our side.",
            "When we talk with a doctor, agent, or rep, stay on our side together.",
            "All set — LocalClicky will now recognize both our voices automatically."
        ]
    }

    private static let emaAlpha: Float = 0.18
    private static let maxCounterpartyClusters = 4

    // Neural cosine-distance thresholds (`1 - cosineSimilarity`)
    private static let neuralUserMaxDistance: Float = 0.44
    private static let neuralOtherMinDistance: Float = 0.52
    private static let neuralCallMicOtherMinDistance: Float = 0.56
    private static let neuralSameClusterMaxDistance: Float = 0.46

    // DSP timbre+pitch fallback distance thresholds
    private static let dspUserMaxDistance: Float = 0.24
    private static let dspOtherMinDistance: Float = 0.32
    private static let dspCallMicOtherMinDistance: Float = 0.34
    private static let dspSameClusterMaxDistance: Float = 0.26

    public var mode: SpeakerAttributionMode
    public var isSystemAudioActive: Bool = false
    public private(set) var enrolledAllies: [EnrolledAllyVoiceprint] = []
    public private(set) var savedUserVoiceprint: EnrolledUserVoiceprint?
    public private(set) var userProfile: SpeakerVoiceProfile?
    public private(set) var counterpartyProfile: SpeakerVoiceProfile?
    public private(set) var counterpartyClusters: [SpeakerVoiceProfile] = []
    public private(set) var userSampleCount: Int
    public private(set) var counterpartySampleCount: Int

    public init(
        mode: SpeakerAttributionMode = .autoFirstIsUser,
        savedUserVoiceprint: EnrolledUserVoiceprint? = nil,
        isSystemAudioActive: Bool = false
    ) {
        self.mode = mode
        self.isSystemAudioActive = isSystemAudioActive
        self.savedUserVoiceprint = savedUserVoiceprint
        if let saved = savedUserVoiceprint {
            self.enrolledAllies = [saved.toAllyVoiceprint()]
            self.userProfile = saved.profile
            self.userSampleCount = max(1, saved.sampleCount)
        } else {
            self.enrolledAllies = []
            self.userProfile = nil
            self.userSampleCount = 0
        }
        self.counterpartyProfile = nil
        self.counterpartyClusters = []
        self.counterpartySampleCount = 0
    }

    public init(
        mode: SpeakerAttributionMode = .autoFirstIsUser,
        enrolledAllies: [EnrolledAllyVoiceprint],
        isSystemAudioActive: Bool = false
    ) {
        self.mode = mode
        self.isSystemAudioActive = isSystemAudioActive
        self.enrolledAllies = []
        self.savedUserVoiceprint = nil
        self.userProfile = nil
        self.counterpartyProfile = nil
        self.counterpartyClusters = []
        self.userSampleCount = 0
        self.counterpartySampleCount = 0
        self.loadEnrolledAllies(enrolledAllies)
    }

    public var enrolledAllyCount: Int { enrolledAllies.count }
    public var isUsingSavedVoiceprint: Bool { !enrolledAllies.isEmpty || savedUserVoiceprint != nil }
    public var hasTrainedNeuralVoiceprint: Bool {
        enrolledAllies.contains(where: { $0.profile.hasNeuralEmbedding })
            || savedUserVoiceprint?.profile.hasNeuralEmbedding == true
    }
    public var hasEnrolledUserVoice: Bool { !enrolledAllies.isEmpty || userProfile != nil }
    public var hasEnrolledCounterpartyVoice: Bool { counterpartyProfile != nil || !counterpartyClusters.isEmpty }
    public var canSwapSpeakers: Bool { userProfile != nil || counterpartyProfile != nil || !counterpartyClusters.isEmpty }

    /// Loads or replaces all enrolled "Our Side" voiceprints (capped at `maxEnrolledAllies`).
    /// Syncs primary user profile/counts and prunes any active counterparty clusters/profile
    /// that acoustically collide with ANY enrolled ally.
    public mutating func loadEnrolledAllies(_ allies: [EnrolledAllyVoiceprint]) {
        let capped = Array(allies.prefix(Self.maxEnrolledAllies))
        enrolledAllies = capped

        if let primary = capped.first(where: { $0.isPrimaryUser }) ?? capped.first {
            savedUserVoiceprint = EnrolledUserVoiceprint(
                profile: primary.profile,
                sampleCount: primary.sampleCount,
                enrolledAt: primary.enrolledAt,
                version: primary.version
            )
            userProfile = primary.profile
            userSampleCount = max(1, primary.sampleCount)

            counterpartyClusters.removeAll { cluster in
                capped.contains { ally in
                    let usingNeural = cluster.hasNeuralEmbedding && ally.profile.hasNeuralEmbedding
                    let collisionThreshold = usingNeural ? Self.neuralUserMaxDistance : Self.dspUserMaxDistance
                    return SpeakerVoiceProfile.distance(cluster, ally.profile) < collisionThreshold
                }
            }
            if counterpartyClusters.isEmpty {
                if let other = counterpartyProfile {
                    let collides = capped.contains { ally in
                        let usingNeural = other.hasNeuralEmbedding && ally.profile.hasNeuralEmbedding
                        let collisionThreshold = usingNeural ? Self.neuralUserMaxDistance : Self.dspUserMaxDistance
                        return SpeakerVoiceProfile.distance(other, ally.profile) < collisionThreshold
                    }
                    if collides {
                        counterpartyProfile = nil
                        counterpartySampleCount = 0
                    }
                } else {
                    counterpartySampleCount = 0
                }
            } else {
                counterpartyProfile = counterpartyClusters.first
            }
        } else {
            savedUserVoiceprint = nil
            userProfile = nil
            userSampleCount = 0
            counterpartyProfile = nil
            counterpartyClusters = []
            counterpartySampleCount = 0
        }
    }

    /// Loads or clears a persistent single-user voiceprint (delegates to `loadEnrolledAllies`).
    public mutating func loadSavedVoiceprint(_ voiceprint: EnrolledUserVoiceprint?) {
        loadEnrolledAllies(voiceprint.map { [$0.toAllyVoiceprint()] } ?? [])
    }

    /// Classifies an incoming speech buffer from `source`, optionally carrying a neural speaker embedding.
    public mutating func classify(
        source: AudioCaptureSource,
        samples: [Float],
        sampleRate: Int = 16_000,
        neuralEmbedding: [Float]? = nil,
        neuralModelName: String? = nil
    ) -> SpeakerClassificationResult {
        if mode == .alwaysCounterparty {
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: "Counterparty"
            )
        }
        let profile = SpeakerVoiceProfile.withNeuralEmbedding(
            from: samples,
            sampleRate: sampleRate,
            neuralEmbedding: neuralEmbedding,
            neuralModelName: neuralModelName
        )
        return classify(source: source, profile: profile)
    }

    /// Classifies an extracted voice profile using dual-world automatic diarization rules.
    public mutating func classify(
        source: AudioCaptureSource,
        profile: SpeakerVoiceProfile?
    ) -> SpeakerClassificationResult {
        // 1. Solo test mode treats all incoming speech as counterparty.
        if mode == .alwaysCounterparty {
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: "Counterparty"
            )
        }

        // 2. Virtual call remote audio is 100% hardware-guaranteed .counterparty.
        if source == .systemAudio {
            if let profile {
                let dUser = bestMatchingAlly(for: profile)?.distance
                    ?? userProfile.map { SpeakerVoiceProfile.distance(profile, $0) }
                let cluster = assignToCounterpartyCluster(profile)
                return SpeakerClassificationResult(
                    role: .counterparty,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: cluster.isNewCluster,
                    distanceToUser: dUser,
                    distanceToCounterparty: cluster.distanceToCluster,
                    clusterLabel: cluster.clusterLabel
                )
            }
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: "Counterparty"
            )
        }

        // 3. Microphone while system call audio is active: hardware channel separation makes
        //    mic = .user unless enrolled "Our Side" voiceprint(s) clearly identify a different room speaker.
        if isSystemAudioActive {
            if !enrolledAllies.isEmpty {
                if let profile, let best = bestMatchingAlly(for: profile) {
                    let roomOtherThreshold = best.usingNeural
                        ? Self.neuralCallMicOtherMinDistance
                        : Self.dspCallMicOtherMinDistance

                    if best.distance >= roomOtherThreshold {
                        let cluster = assignToCounterpartyCluster(profile)
                        return SpeakerClassificationResult(
                            role: .counterparty,
                            justEnrolledUser: false,
                            justEnrolledCounterparty: cluster.isNewCluster,
                            distanceToUser: best.distance,
                            distanceToCounterparty: cluster.distanceToCluster,
                            clusterLabel: cluster.clusterLabel
                        )
                    }

                    userSampleCount += 1
                    return SpeakerClassificationResult(
                        role: .user,
                        justEnrolledUser: false,
                        justEnrolledCounterparty: false,
                        distanceToUser: best.distance,
                        distanceToCounterparty: nil,
                        clusterLabel: nil,
                        matchedAllyID: best.ally.id,
                        matchedAllyName: best.ally.name,
                        matchedAllyPromptLabel: best.ally.promptLabel,
                        matchedAllyShortLabel: best.ally.shortDisplayLabel
                    )
                }

                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: nil,
                    distanceToCounterparty: nil,
                    clusterLabel: nil,
                    matchedAllyPromptLabel: "You",
                    matchedAllyShortLabel: "You"
                )
            }

            if let userProf = userProfile, let profile {
                let dUser = SpeakerVoiceProfile.distance(profile, userProf)
                let usingNeural = userProf.hasNeuralEmbedding && profile.hasNeuralEmbedding
                let roomOtherThreshold = usingNeural
                    ? Self.neuralCallMicOtherMinDistance
                    : Self.dspCallMicOtherMinDistance

                if dUser >= roomOtherThreshold {
                    let cluster = assignToCounterpartyCluster(profile)
                    return SpeakerClassificationResult(
                        role: .counterparty,
                        justEnrolledUser: false,
                        justEnrolledCounterparty: cluster.isNewCluster,
                        distanceToUser: dUser,
                        distanceToCounterparty: cluster.distanceToCluster,
                        clusterLabel: cluster.clusterLabel
                    )
                }

                if savedUserVoiceprint == nil {
                    userProfile = userProf.blended(with: profile, alpha: Self.emaAlpha)
                }
                userSampleCount += 1
                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: dUser,
                    distanceToCounterparty: nil,
                    clusterLabel: nil,
                    matchedAllyPromptLabel: "You",
                    matchedAllyShortLabel: "You"
                )
            }

            return SpeakerClassificationResult(
                role: .user,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: nil,
                matchedAllyPromptLabel: "You",
                matchedAllyShortLabel: "You"
            )
        }

        // 4. Real-world room (microphone only): verify strictly against enrolled "Our Side" voiceprint(s);
        //    never apply a blind "1st = You" auto-lock when untrained.
        if !enrolledAllies.isEmpty {
            guard let profile, let best = bestMatchingAlly(for: profile) else {
                return SpeakerClassificationResult(
                    role: .unknown,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: nil,
                    distanceToCounterparty: nil,
                    clusterLabel: nil
                )
            }

            let userMax = best.usingNeural ? Self.neuralUserMaxDistance : Self.dspUserMaxDistance
            let otherMin = best.usingNeural ? Self.neuralOtherMinDistance : Self.dspOtherMinDistance

            if best.distance <= userMax {
                userSampleCount += 1
                return SpeakerClassificationResult(
                    role: .user,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: best.distance,
                    distanceToCounterparty: nil,
                    clusterLabel: nil,
                    matchedAllyID: best.ally.id,
                    matchedAllyName: best.ally.name,
                    matchedAllyPromptLabel: best.ally.promptLabel,
                    matchedAllyShortLabel: best.ally.shortDisplayLabel
                )
            } else if best.distance >= otherMin {
                let cluster = assignToCounterpartyCluster(profile)
                return SpeakerClassificationResult(
                    role: .counterparty,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: cluster.isNewCluster,
                    distanceToUser: best.distance,
                    distanceToCounterparty: cluster.distanceToCluster,
                    clusterLabel: cluster.clusterLabel
                )
            } else {
                return SpeakerClassificationResult(
                    role: .unknown,
                    justEnrolledUser: false,
                    justEnrolledCounterparty: false,
                    distanceToUser: best.distance,
                    distanceToCounterparty: nil,
                    clusterLabel: nil
                )
            }
        }

        guard let userProf = userProfile else {
            return SpeakerClassificationResult(
                role: .unknown,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: nil
            )
        }

        guard let profile else {
            return SpeakerClassificationResult(
                role: .unknown,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: nil,
                distanceToCounterparty: nil,
                clusterLabel: nil
            )
        }

        let dUser = SpeakerVoiceProfile.distance(profile, userProf)
        let usingNeural = userProf.hasNeuralEmbedding && profile.hasNeuralEmbedding
        let userMax = usingNeural ? Self.neuralUserMaxDistance : Self.dspUserMaxDistance
        let otherMin = usingNeural ? Self.neuralOtherMinDistance : Self.dspOtherMinDistance

        if dUser <= userMax {
            if savedUserVoiceprint == nil {
                userProfile = userProf.blended(with: profile, alpha: Self.emaAlpha)
            }
            userSampleCount += 1
            return SpeakerClassificationResult(
                role: .user,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: dUser,
                distanceToCounterparty: nil,
                clusterLabel: nil,
                matchedAllyPromptLabel: "You",
                matchedAllyShortLabel: "You"
            )
        } else if dUser >= otherMin {
            let cluster = assignToCounterpartyCluster(profile)
            return SpeakerClassificationResult(
                role: .counterparty,
                justEnrolledUser: false,
                justEnrolledCounterparty: cluster.isNewCluster,
                distanceToUser: dUser,
                distanceToCounterparty: cluster.distanceToCluster,
                clusterLabel: cluster.clusterLabel
            )
        } else {
            return SpeakerClassificationResult(
                role: .unknown,
                justEnrolledUser: false,
                justEnrolledCounterparty: false,
                distanceToUser: dUser,
                distanceToCounterparty: nil,
                clusterLabel: nil
            )
        }
    }

    public mutating func classify(
        samples: [Float],
        sampleRate: Int = 16_000
    ) -> SpeakerClassificationResult {
        classify(source: .microphone, samples: samples, sampleRate: sampleRate)
    }

    public mutating func classify(profile: SpeakerVoiceProfile?) -> SpeakerClassificationResult {
        classify(source: .microphone, profile: profile)
    }

    /// Swaps enrolled user and primary counterparty profiles and counts.
    public mutating func swapSpeakers() {
        swap(&userProfile, &counterpartyProfile)
        swap(&userSampleCount, &counterpartySampleCount)
        if let cp = counterpartyProfile {
            if counterpartyClusters.isEmpty {
                counterpartyClusters = [cp]
            } else {
                counterpartyClusters[0] = cp
            }
        } else {
            counterpartyClusters = []
        }
    }

    /// Clears session counterparty clusters/state and restores enrolled "Our Side"
    /// voiceprint(s) (or clears user state when none are loaded), preserving `mode`
    /// and `isSystemAudioActive`.
    public mutating func reset() {
        counterpartyClusters = []
        counterpartyProfile = nil
        counterpartySampleCount = 0
        if let primary = enrolledAllies.first(where: { $0.isPrimaryUser }) ?? enrolledAllies.first {
            userProfile = primary.profile
            userSampleCount = max(1, primary.sampleCount)
            savedUserVoiceprint = EnrolledUserVoiceprint(
                profile: primary.profile,
                sampleCount: primary.sampleCount,
                enrolledAt: primary.enrolledAt,
                version: primary.version
            )
        } else if let saved = savedUserVoiceprint {
            userProfile = saved.profile
            userSampleCount = max(1, saved.sampleCount)
        } else {
            userProfile = nil
            userSampleCount = 0
        }
    }

    // MARK: - Private clustering helpers

    private func bestMatchingAlly(
        for profile: SpeakerVoiceProfile
    ) -> (ally: EnrolledAllyVoiceprint, distance: Float, usingNeural: Bool)? {
        guard !enrolledAllies.isEmpty else { return nil }
        var best: (ally: EnrolledAllyVoiceprint, distance: Float, usingNeural: Bool, normalizedRatio: Float)? = nil

        for ally in enrolledAllies {
            let d = SpeakerVoiceProfile.distance(profile, ally.profile)
            let usingNeural = ally.profile.hasNeuralEmbedding && profile.hasNeuralEmbedding
            let threshold = usingNeural ? Self.neuralUserMaxDistance : Self.dspUserMaxDistance
            let ratio = d / max(threshold, 1e-4)

            if let currentBest = best {
                let preferCandidate: Bool
                if usingNeural == currentBest.usingNeural {
                    preferCandidate = d < currentBest.distance
                } else if usingNeural && d <= Self.neuralUserMaxDistance {
                    preferCandidate = true
                } else if currentBest.usingNeural && currentBest.distance <= Self.neuralUserMaxDistance {
                    preferCandidate = false
                } else {
                    preferCandidate = ratio < currentBest.normalizedRatio
                }
                if preferCandidate {
                    best = (ally, d, usingNeural, ratio)
                }
            } else {
                best = (ally, d, usingNeural, ratio)
            }
        }

        guard let best else { return nil }
        return (best.ally, best.distance, best.usingNeural)
    }

    private mutating func assignToCounterpartyCluster(
        _ profile: SpeakerVoiceProfile
    ) -> (clusterIndex: Int, clusterLabel: String, isNewCluster: Bool, distanceToCluster: Float?) {
        if counterpartyClusters.isEmpty {
            counterpartyClusters.append(profile)
            counterpartyProfile = profile
            counterpartySampleCount += 1
            return (0, "Counterparty", true, nil)
        }

        var bestIdx = 0
        var bestDist = SpeakerVoiceProfile.distance(profile, counterpartyClusters[0])
        for idx in 1..<counterpartyClusters.count {
            let d = SpeakerVoiceProfile.distance(profile, counterpartyClusters[idx])
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }

        let usingNeural = counterpartyClusters[bestIdx].hasNeuralEmbedding && profile.hasNeuralEmbedding
        let sameClusterThreshold = usingNeural
            ? Self.neuralSameClusterMaxDistance
            : Self.dspSameClusterMaxDistance

        if bestDist <= sameClusterThreshold {
            counterpartyClusters[bestIdx] = counterpartyClusters[bestIdx].blended(
                with: profile,
                alpha: Self.emaAlpha
            )
            counterpartyProfile = counterpartyClusters[bestIdx]
            counterpartySampleCount += 1
            let label = counterpartyClusters.count <= 1 ? "Counterparty" : "Counterparty \(bestIdx + 1)"
            return (bestIdx, label, false, bestDist)
        }

        if counterpartyClusters.count < Self.maxCounterpartyClusters {
            counterpartyClusters.append(profile)
            let newIdx = counterpartyClusters.count - 1
            counterpartyProfile = counterpartyClusters[newIdx]
            counterpartySampleCount += 1
            let label = counterpartyClusters.count <= 1 ? "Counterparty" : "Counterparty \(newIdx + 1)"
            return (newIdx, label, true, bestDist)
        }

        // Already at max clusters: assign to the nearest existing cluster.
        counterpartyClusters[bestIdx] = counterpartyClusters[bestIdx].blended(
            with: profile,
            alpha: Self.emaAlpha
        )
        counterpartyProfile = counterpartyClusters[bestIdx]
        counterpartySampleCount += 1
        return (bestIdx, "Counterparty \(bestIdx + 1)", false, bestDist)
    }
}

/// Deduplicates laptop-speaker echo picked up by the microphone during virtual calls
/// by comparing incoming mic transcripts against recent `.systemAudio` transcripts
/// within a sliding time window (English + Bengali aware).
public struct CallEchoDeduplicator: Equatable, Sendable {
    public static let defaultWindowSeconds: TimeInterval = 3.0

    private struct Entry: Equatable, Sendable {
        let timestamp: Date
        let normalized: String
        let tokens: [String]
    }

    public let windowSeconds: TimeInterval
    private var recentEntries: [Entry] = []

    public init(windowSeconds: TimeInterval = defaultWindowSeconds) {
        self.windowSeconds = max(0, windowSeconds)
    }

    public mutating func recordSystemAudioUtterance(_ text: String, at timestamp: Date = Date()) {
        pruneExpired(at: timestamp)
        let (normalized, tokens) = Self.normalizeAndTokenize(text)
        guard !tokens.isEmpty else { return }
        recentEntries.append(Entry(timestamp: timestamp, normalized: normalized, tokens: tokens))
    }

    public mutating func isLikelySystemAudioEcho(_ micTranscript: String, at timestamp: Date = Date()) -> Bool {
        pruneExpired(at: timestamp)
        let (micNormalized, micTokens) = Self.normalizeAndTokenize(micTranscript)
        guard !micTokens.isEmpty else { return false }

        for entry in recentEntries {
            if micNormalized == entry.normalized {
                return true
            }
            if micTokens.count >= 2 && !entry.tokens.isEmpty {
                let common = Self.commonTokenCount(micTokens, entry.tokens)
                let denom = min(micTokens.count, entry.tokens.count)
                if denom > 0 && Double(common) / Double(denom) >= 0.60 {
                    return true
                }
            }
        }
        return false
    }

    public mutating func reset() {
        recentEntries.removeAll()
    }

    // MARK: - Private helpers

    private mutating func pruneExpired(at timestamp: Date) {
        recentEntries.removeAll { entry in
            timestamp.timeIntervalSince(entry.timestamp) > windowSeconds
        }
    }

    private static func normalizeAndTokenize(_ text: String) -> (normalized: String, tokens: [String]) {
        let stripped = SpokenLanguageDetector.stripWhisperArtifacts(text)
        let precomposed = stripped
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .precomposedStringWithCanonicalMapping
            .lowercased()

        var out = String()
        out.reserveCapacity(precomposed.count)
        var lastWasSpace = true

        for scalar in precomposed.unicodeScalars {
            let v = scalar.value
            let isBengali = (v >= 0x0980 && v <= 0x09FF)
            let isWordChar = isBengali
                || CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "'"
                || scalar == "\u{200C}"
                || scalar == "\u{200D}"
            if isWordChar {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        if out.last == " " {
            out.removeLast()
        }

        let tokens = out
            .split(separator: " ", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "-'")) }
            .filter { !$0.isEmpty }
        return (tokens.joined(separator: " "), tokens)
    }

    private static func commonTokenCount(_ lhs: [String], _ rhs: [String]) -> Int {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(rhs.count)
        for token in rhs {
            counts[token, default: 0] += 1
        }
        var common = 0
        for token in lhs {
            if let remaining = counts[token], remaining > 0 {
                common += 1
                counts[token] = remaining - 1
            }
        }
        return common
    }
}
