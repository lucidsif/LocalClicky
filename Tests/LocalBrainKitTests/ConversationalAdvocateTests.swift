import Foundation
import XCTest
@testable import LocalBrainKit

final class ConversationalAdvocateTests: XCTestCase {
    // MARK: - LocalSpeechServerClient

    func testSpeechServerLoopbackURLValidation() {
        XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(LocalSpeechServerClient.defaultBaseURL))
        XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://127.0.0.1:8301")!))
        XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(URL(string: "https://127.0.0.1:8301")!))
        XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://localhost:8301")!))
        XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://[::1]:8301")!))

        XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(URL(string: "https://example.com")!))
        XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://192.168.1.5:8301")!))
        XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(URL(string: "ftp://127.0.0.1:8301")!))
        XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://127.0.0.1:3773")!))
        XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(URL(string: "http://localhost:3774")!))
    }

    func testSpeechServerRejectsNonLoopbackNetworkCalls() async {
        let remoteURL = URL(string: "https://example.com")!
        let client = LocalSpeechServerClient(baseURL: remoteURL)

        let health = await client.checkHealth(timeoutSeconds: 0.2)
        XCTAssertNil(health)

        do {
            _ = try await client.transcribe(wavData: Data([0x52, 0x49, 0x46, 0x46]), language: "bn")
            XCTFail("Expected nonLoopbackURL error for transcribe")
        } catch let error as LocalSpeechServerError {
            XCTAssertEqual(error, .nonLoopbackURL(remoteURL.absoluteString))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await client.synthesizeSpeech(text: "Hello", voice: "English (Female)")
            XCTFail("Expected nonLoopbackURL error for synthesizeSpeech")
        } catch let error as LocalSpeechServerError {
            XCTAssertEqual(error, .nonLoopbackURL(remoteURL.absoluteString))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBuildMultipartBodyWithAndWithoutLanguage() throws {
        let wavBytes = Data("RIFF\u{00}WAVEfmt ".utf8)
        let boundary = "TEST-BOUNDARY-123"

        let withLang = LocalSpeechServerClient.buildMultipartBody(
            wavData: wavBytes,
            language: "bn",
            boundary: boundary
        )
        let withLangString = try XCTUnwrap(String(data: withLang, encoding: .utf8))
        XCTAssertTrue(withLangString.contains("--\(boundary)\r\n"))
        XCTAssertTrue(withLangString.contains("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n"))
        XCTAssertTrue(withLangString.contains("Content-Type: audio/wav\r\n\r\n"))
        XCTAssertTrue(withLangString.contains("Content-Disposition: form-data; name=\"language\"\r\n\r\nbn\r\n"))
        XCTAssertTrue(withLangString.hasSuffix("--\(boundary)--\r\n"))

        let withoutLang = LocalSpeechServerClient.buildMultipartBody(
            wavData: wavBytes,
            language: nil,
            boundary: boundary
        )
        let withoutLangString = try XCTUnwrap(String(data: withoutLang, encoding: .utf8))
        XCTAssertTrue(withoutLangString.contains("filename=\"audio.wav\""))
        XCTAssertFalse(withoutLangString.contains("name=\"language\""))
        XCTAssertTrue(withoutLangString.hasSuffix("--\(boundary)--\r\n"))

        let blankLang = LocalSpeechServerClient.buildMultipartBody(
            wavData: wavBytes,
            language: "   ",
            boundary: boundary
        )
        let blankLangString = try XCTUnwrap(String(data: blankLang, encoding: .utf8))
        XCTAssertFalse(blankLangString.contains("name=\"language\""))
    }

    func testSpeechServerHealthAndTranscriptionJSONDecoding() throws {
        let healthJSON = """
        {
          "ok": true,
          "dual_worker": true,
          "stt_backend": "whisper-large-v3-turbo",
          "tts_backend": "svara-tts-v1-8bit",
          "sample_rate": 24000
        }
        """.data(using: .utf8)!
        let health = try JSONDecoder().decode(LocalSpeechServerHealth.self, from: healthJSON)
        XCTAssertEqual(health.ok, true)
        XCTAssertEqual(health.dualWorker, true)
        XCTAssertEqual(health.sttBackend, "whisper-large-v3-turbo")
        XCTAssertEqual(health.ttsBackend, "svara-tts-v1-8bit")
        XCTAssertEqual(health.sampleRate, 24000)

        let fullTranscriptionJSON = """
        {
          "text": "আমি ভালো আছি।",
          "lang": "bn",
          "bengali_chars": 11,
          "devanagari_chars": 0,
          "devanagari_bleed_rate": 0.0,
          "bengali_ratio": 1.0
        }
        """.data(using: .utf8)!
        let fullResult = try JSONDecoder().decode(LocalSpeechTranscriptionResult.self, from: fullTranscriptionJSON)
        XCTAssertEqual(fullResult.text, "আমি ভালো আছি।")
        XCTAssertEqual(fullResult.lang, "bn")
        XCTAssertEqual(fullResult.bengaliChars, 11)
        XCTAssertEqual(fullResult.devanagariChars, 0)
        XCTAssertEqual(fullResult.devanagariBleedRate, 0.0)
        XCTAssertEqual(fullResult.bengaliRatio, 1.0)

        let minimalOpenAIJSON = #"{"text":"Standard OpenAI response."}"#.data(using: .utf8)!
        let minimalResult = try JSONDecoder().decode(LocalSpeechTranscriptionResult.self, from: minimalOpenAIJSON)
        XCTAssertEqual(minimalResult.text, "Standard OpenAI response.")
        XCTAssertNil(minimalResult.lang)
        XCTAssertNil(minimalResult.bengaliChars)
        XCTAssertNil(minimalResult.devanagariBleedRate)
    }

    func testRecommendedVoiceForSpokenLanguage() {
        XCTAssertEqual(LocalSpeechServerClient.recommendedVoice(for: .bengali), "Bengali (Female)")
        XCTAssertEqual(LocalSpeechServerClient.recommendedVoice(for: .english), "English (Female)")
    }

    // MARK: - AdvocateNoiseGate

    func testNoiseGateDropsBackchannelsFillersAndArtifacts() {
        let shouldDrop = [
            "",
            "   \n\t ",
            "[BLANK_AUDIO]",
            "(silence)",
            "[music] (inaudible)",
            "yeah",
            "Yes.",
            "okay!",
            "mm-hm",
            "uh-huh",
            "got it",
            "thank you",
            "Hello",
            "um, well, like, yeah okay",
            "হুঁ",
            "হ্যাঁ",
            "আচ্ছা",
            "ঠিক আছে",
            "ওকে",
            "ধন্যবাদ",
            "হ্যালো",
            "হ্যাঁ আচ্ছা ঠিক আছে",
            // Fewer than 4 content words without strong clinical/numeric cue:
            "Nice weather today",
            "We can talk later",
            "It is very warm",
        ]

        for sample in shouldDrop {
            XCTAssertFalse(
                AdvocateNoiseGate.shouldEvaluate(sample),
                "Expected noise gate to drop: \(sample)"
            )
        }
    }

    func testNoiseGateDropsNearDuplicates() {
        let previous = "I recommend starting blood leech therapy immediately today"
        XCTAssertFalse(
            AdvocateNoiseGate.shouldEvaluate(
                "I recommend starting blood leech therapy immediately today.",
                previousEvaluatedText: previous
            )
        )
        XCTAssertFalse(
            AdvocateNoiseGate.shouldEvaluate(
                "i recommend starting blood leech therapy immediately toda",
                previousEvaluatedText: previous
            )
        )
        XCTAssertTrue(
            AdvocateNoiseGate.shouldEvaluate(
                "This is only used in rare one percent microvascular salvage cases",
                previousEvaluatedText: previous
            )
        )
    }

    func testNoiseGatePassesSubstantiveAndThreeWordClinicalOrNumericClaims() {
        let shouldPass = [
            "I recommend trying blood leech therapy before any blood tests.",
            "Try leech therapy",
            "Pay $500 today",
            "Sign contract now",
            "Take 500mg dose",
            "ওষুধ তিনবার খান",
            "আমরা আজকে রক্ত জোঁক থেরাপি শুরু করতে পারি কোনো পরীক্ষা ছাড়াই।",
            "The warranty excludes water damage unless you register within seven days.",
        ]

        for sample in shouldPass {
            XCTAssertTrue(
                AdvocateNoiseGate.shouldEvaluate(sample),
                "Expected noise gate to pass: \(sample)"
            )
        }
    }

    // MARK: - AdvocateSessionState

    func testSessionStateRollingTurnsCappedAt12() {
        var state = AdvocateSessionState()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 1...16 {
            state.appendTurn(
                AdvocateTranscriptTurn(
                    timestamp: baseDate.addingTimeInterval(Double(i)),
                    speakerLabel: "other",
                    text: "Utterance number \(i) with enough words"
                )
            )
        }

        XCTAssertEqual(state.rollingTurns.count, AdvocateSessionState.maxRollingTurns)
        XCTAssertEqual(state.rollingTurns.first?.text, "Utterance number 5 with enough words")
        XCTAssertEqual(state.rollingTurns.last?.text, "Utterance number 16 with enough words")
    }

    func testSessionStateClaimsLedgerCapDedupAndAlwaysRecorded() {
        var state = AdvocateSessionState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Claim recorded even on .noop
        let noopEval = AdvocateEvaluation(
            action: .noop,
            severity: .low,
            claimSummary: "",
            verdictBadge: "",
            claimToRecord: "Practitioner quoted $200 consultation fee"
        )
        XCTAssertNil(state.apply(noopEval, now: t0))
        XCTAssertEqual(state.claimsLedger, ["Practitioner quoted $200 consultation fee"])

        // Case-insensitive dedup
        let dupEval = AdvocateEvaluation(
            action: .noop,
            severity: .low,
            claimSummary: "",
            verdictBadge: "",
            claimToRecord: "  practitioner quoted $200 consultation fee  "
        )
        XCTAssertNil(state.apply(dupEval, now: t0.addingTimeInterval(1)))
        XCTAssertEqual(state.claimsLedger.count, 1)

        // Fill past maxClaimsLedgerItems (24)
        for i in 2...30 {
            let eval = AdvocateEvaluation(
                action: .noop,
                severity: .low,
                claimSummary: "",
                verdictBadge: "",
                claimToRecord: "Recorded factual claim #\(i)"
            )
            _ = state.apply(eval, now: t0.addingTimeInterval(Double(i)))
        }

        XCTAssertEqual(state.claimsLedger.count, AdvocateSessionState.maxClaimsLedgerItems)
        XCTAssertEqual(state.claimsLedger.first, "Recorded factual claim #7")
        XCTAssertEqual(state.claimsLedger.last, "Recorded factual claim #30")
    }

    func testSessionStateCooldownSuppressesLowMediumAndBypassesForHighOrContradiction() {
        XCTAssertEqual(AdvocateSessionState.visualCooldownSeconds, 2.0)
        XCTAssertEqual(AdvocateSessionState.promptRollingTurnsLimit, 8)
        XCTAssertEqual(AdvocateSessionState.promptClaimsLedgerLimit, 16)

        var state = AdvocateSessionState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let first = AdvocateEvaluation(
            action: .verify,
            severity: .medium,
            claimSummary: "Claims 90% recovery rate",
            verdictBadge: "Ask for source",
            askPrompt: "Pause & ask: What study is that number from?",
            visualMark: .questionCallout,
            claimToRecord: "Claimed 90% recovery rate"
        )
        XCTAssertNotNil(state.apply(first, now: t0))
        XCTAssertEqual(state.activeCallouts.count, 1)

        // 1 second later (inside 2.0s cooldown): low-severity support is suppressed, but its claim is still recorded!
        let suppressed = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Standard intake question",
            verdictBadge: "Looks reasonable",
            visualMark: .checkmark,
            claimToRecord: "Asked about prior allergies"
        )
        XCTAssertNil(state.apply(suppressed, now: t0.addingTimeInterval(1.0)))
        XCTAssertEqual(state.activeCallouts.count, 1)
        XCTAssertTrue(state.claimsLedger.contains("Asked about prior allergies"))

        // 1.5 seconds later (inside 2.0s cooldown): high-severity caution bypasses cooldown
        let highCaution = AdvocateEvaluation(
            action: .caution,
            severity: .high,
            claimSummary: "Suggests blood leech therapy without diagnosis",
            verdictBadge: "No diagnosis yet",
            askPrompt: "Pause & ask: Why recommend this before diagnosing what we're treating?",
            visualMark: .warningBox,
            claimToRecord: "Recommended blood leech therapy before diagnosis"
        )
        let highCallout = state.apply(highCaution, now: t0.addingTimeInterval(1.5))
        XCTAssertNotNil(highCallout)
        XCTAssertTrue(highCallout?.pinned == true)
        XCTAssertNil(highCallout?.expiresAt)

        // 2.5 seconds later (1s after highCaution, inside 2.0s cooldown): contradiction also bypasses cooldown even at medium severity
        let contradiction = AdvocateEvaluation(
            action: .contradiction,
            severity: .medium,
            claimSummary: "Now says no side effects after earlier mentioning bleeding risk",
            verdictBadge: "Contradiction",
            askPrompt: "Pause & ask: Earlier you mentioned bleeding risk—which is accurate?",
            visualMark: .warningBox
        )
        let contradictionCallout = state.apply(contradiction, now: t0.addingTimeInterval(2.5))
        XCTAssertNotNil(contradictionCallout)
        XCTAssertTrue(contradictionCallout?.pinned == true)
        XCTAssertEqual(state.activeCallouts.count, 3)

        // At t0 + 5.0s (> 2.0s after t0+2.5s): normal callout is allowed again
        let resumed = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Acknowledged need for lab work first",
            verdictBadge: "Good step",
            visualMark: .checkmark
        )
        XCTAssertNotNil(state.apply(resumed, now: t0.addingTimeInterval(5.0)))
    }

    func testSessionStateMaxCalloutsPreservesPinnedHighExpiryAndDismissal() throws {
        var state = AdvocateSessionState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let pinnedHigh = AdvocateEvaluation(
            action: .caution,
            severity: .high,
            claimSummary: "Unusual procedure suggested before diagnosis",
            verdictBadge: "High caution",
            askPrompt: "Pause & ask: Why this before testing?",
            visualMark: .warningBox
        )
        let pinnedCard = try XCTUnwrap(state.apply(pinnedHigh, now: t0))
        XCTAssertTrue(pinnedCard.pinned)
        XCTAssertNil(pinnedCard.expiresAt)

        let ephemeral1 = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Confirmed sterile equipment",
            verdictBadge: "Reasonable",
            visualMark: .checkmark
        )
        let card1 = try XCTUnwrap(state.apply(ephemeral1, now: t0.addingTimeInterval(6)))
        XCTAssertFalse(card1.pinned)
        XCTAssertEqual(card1.expiresAt, t0.addingTimeInterval(66))

        let ephemeral2 = AdvocateEvaluation(
            action: .verify,
            severity: .low,
            claimSummary: "Mentioned weekly follow-up",
            verdictBadge: "Clarify schedule",
            visualMark: .questionCallout
        )
        let card2 = try XCTUnwrap(state.apply(ephemeral2, now: t0.addingTimeInterval(12)))
        XCTAssertFalse(card2.pinned)
        XCTAssertEqual(state.activeCallouts.count, 3)

        let ephemeral3 = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Explained rare-case indication",
            verdictBadge: "Rare edge case",
            visualMark: .checkmark
        )
        let card3 = try XCTUnwrap(state.apply(ephemeral3, now: t0.addingTimeInterval(18)))
        XCTAssertEqual(state.activeCallouts.count, 4)

        let ephemeral4 = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Offered printed aftercare sheet",
            verdictBadge: "Good step",
            visualMark: .checkmark
        )
        let card4 = try XCTUnwrap(state.apply(ephemeral4, now: t0.addingTimeInterval(24)))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)

        // Adding a 6th card at t0+30s (before card1 expires at t0+66s) should evict ephemeral card1,
        // NOT the older pinnedHigh card!
        let ephemeral5 = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Asked about medication history",
            verdictBadge: "Good intake",
            visualMark: .checkmark
        )
        let card5 = try XCTUnwrap(state.apply(ephemeral5, now: t0.addingTimeInterval(30)))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == pinnedCard.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card5.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card4.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card3.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card2.id }))
        XCTAssertFalse(state.activeCallouts.contains(where: { $0.id == card1.id }))

        // Ephemeral cards remain alive at t0+50s (within 60s lifetime).
        state.pruneExpiredCallouts(now: t0.addingTimeInterval(50))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)

        // After 60s ephemeral lifetime passes for all ephemeral cards (t0+95s), only pinnedHigh remains.
        state.pruneExpiredCallouts(now: t0.addingTimeInterval(95))
        XCTAssertEqual(state.activeCallouts.map(\.id), [pinnedCard.id])

        // Manual dismissal removes the pinned card.
        state.dismissCallout(id: pinnedCard.id)
        XCTAssertTrue(state.activeCallouts.isEmpty)
    }

    // MARK: - AdvocatePromptBuilder & AdvocateResponseParser

    func testAyurvedicBloodLeechCautionThenRareCaseCheckmarkFlow() throws {
        let brief = AdvocateBrief(
            counterparty: "Ayurvedic practitioner",
            goal: AdvocatePreset.medical.exampleGoal,
            backgroundNotes: "I know nothing about Ayurveda; haven't shared diagnosis yet",
            calloutLanguage: .english,
            preset: .medical
        )
        XCTAssertTrue(brief.isConfigured)

        var state = AdvocateSessionState(brief: brief)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let turn1Utterance = "I think we should start with blood leech therapy right away."
        state.appendTurn(AdvocateTranscriptTurn(timestamp: t0, speakerLabel: "other", text: turn1Utterance))
        let messages1 = AdvocatePromptBuilder.buildMessages(state: state, latestUtterance: turn1Utterance)
        XCTAssertEqual(messages1.count, 2)
        XCTAssertEqual(messages1[0].role, "system")
        XCTAssertEqual(messages1[1].role, "user")
        XCTAssertTrue(messages1.allSatisfy { $0.images.isEmpty })
        XCTAssertTrue(messages1[1].content.contains("Ayurvedic practitioner"))
        XCTAssertTrue(messages1[1].content.contains("haven't shared diagnosis yet"))
        XCTAssertTrue(messages1[1].content.contains(turn1Utterance))

        let rawTurn1Response = """
        {
          "action": "caution",
          "severity": "high",
          "claim_summary": "Recommended blood leech therapy before taking any diagnosis or medical history",
          "verdict_badge": "Unusual — no diagnosis",
          "ask_prompt": "Pause & ask: Why recommend this before diagnosing what we're treating?",
          "visual_mark": "warning_box",
          "claim_to_record": "Practitioner recommended blood leech therapy prior to diagnosis"
        }
        """
        let eval1 = try XCTUnwrap(AdvocateResponseParser.parse(rawTurn1Response))
        XCTAssertEqual(eval1.action, .caution)
        XCTAssertEqual(eval1.severity, .high)
        XCTAssertEqual(eval1.visualMark, .warningBox)
        XCTAssertEqual(eval1.askPrompt, "Pause & ask: Why recommend this before diagnosing what we're treating?")

        let callout1 = try XCTUnwrap(state.apply(eval1, now: t0))
        XCTAssertTrue(callout1.pinned)
        XCTAssertEqual(state.claimsLedger, ["Practitioner recommended blood leech therapy prior to diagnosis"])

        // Turn 2: Practitioner clarifies it's only for a rare ~1% venous-congestion case after testing.
        let t2 = t0.addingTimeInterval(8.0)
        let turn2Utterance = "To clarify, we only consider that in maybe one percent of stubborn venous congestion cases after full labs."
        state.appendTurn(AdvocateTranscriptTurn(timestamp: t2, speakerLabel: "other", text: turn2Utterance))

        let messages2 = AdvocatePromptBuilder.buildMessages(state: state, latestUtterance: turn2Utterance)
        XCTAssertTrue(messages2[1].content.contains("Practitioner recommended blood leech therapy prior to diagnosis"))
        XCTAssertTrue(messages2[1].content.contains(turn2Utterance))

        let rawTurn2Response = """
        {
          "action": "support",
          "severity": "low",
          "claim_summary": "Clarified it is only a ~1% rare edge case after diagnostic labs",
          "verdict_badge": "Rare edge case",
          "ask_prompt": null,
          "visual_mark": "checkmark",
          "claim_to_record": "Clarified leech therapy is ~1% rare case only after labs"
        }
        """
        let eval2 = try XCTUnwrap(AdvocateResponseParser.parse(rawTurn2Response))
        XCTAssertEqual(eval2.action, .support)
        XCTAssertEqual(eval2.visualMark, .checkmark)
        XCTAssertNil(eval2.askPrompt)

        let callout2 = try XCTUnwrap(state.apply(eval2, now: t2))
        XCTAssertFalse(callout2.pinned)
        XCTAssertEqual(callout2.evaluation.visualMark, .checkmark)
        XCTAssertEqual(state.activeCallouts.count, 2)
        XCTAssertEqual(state.claimsLedger.count, 2)
    }

    func testResponseParserStripsThinkingBlocksCodeFencesAndDefaultsVisualMark() throws {
        let wrapped = """
        <think>
        The user is talking about a contract. Let me consider { "action": "noop" } vs caution.
        This has a hidden cancellation fee, so caution!
        </think>
        ```json
        {
          "action": "CAUTION",
          "severity": "HIGH",
          "claim_summary": "Hidden 25% cancellation penalty buried in fine print",
          "verdict_badge": "Hidden fee",
          "ask_prompt": "Pause & ask: Can you show the cancellation fee terms in writing?",
          "claim_to_record": "25% cancellation penalty mentioned"
        }
        ```
        """

        let parsed = try XCTUnwrap(AdvocateResponseParser.parse(wrapped))
        XCTAssertEqual(parsed.action, .caution)
        XCTAssertEqual(parsed.severity, .high)
        XCTAssertEqual(parsed.visualMark, .warningBox)
        XCTAssertEqual(parsed.claimSummary, "Hidden 25% cancellation penalty buried in fine print")
        XCTAssertEqual(parsed.claimToRecord, "25% cancellation penalty mentioned")

        // Verify default visual_mark mapping when omitted
        let supportParsed = try XCTUnwrap(AdvocateResponseParser.parse(#"{"action":"support","severity":"low","claim_summary":"Looks consistent","verdict_badge":"Consistent"}"#))
        XCTAssertEqual(supportParsed.visualMark, .checkmark)

        let verifyParsed = try XCTUnwrap(AdvocateResponseParser.parse(#"{"action":"verify","severity":"medium","claim_summary":"Unverified statistic","verdict_badge":"Verify stat"}"#))
        XCTAssertEqual(verifyParsed.visualMark, .questionCallout)

        let contradictionParsed = try XCTUnwrap(AdvocateResponseParser.parse(#"{"action":"contradiction","claim_summary":"Price changed from $100 to $150","verdict_badge":"Price conflict"}"#))
        XCTAssertEqual(contradictionParsed.visualMark, .warningBox)
        XCTAssertEqual(contradictionParsed.severity, .medium)

        let noopParsed = try XCTUnwrap(AdvocateResponseParser.parse(#"{"action":"noop"}"#))
        XCTAssertEqual(noopParsed.visualMark, .none)
        XCTAssertEqual(noopParsed.severity, .low)

        // Invalid outputs return nil
        XCTAssertNil(AdvocateResponseParser.parse("No JSON here at all"))
        XCTAssertNil(AdvocateResponseParser.parse(#"{"severity":"high"}"#))
        XCTAssertNil(AdvocateResponseParser.parse(#"{"action":"unknown_action"}"#))
    }

    func testBengaliCalloutLanguageInstructionInAutoAndExplicitModes() {
        let explicitBengaliBrief = AdvocateBrief(
            counterparty: "ডাক্তার",
            goal: "নিরাপদ চিকিৎসা",
            calloutLanguage: .bengali,
            preset: .medical
        )
        let explicitMessages = AdvocatePromptBuilder.buildMessages(
            state: AdvocateSessionState(brief: explicitBengaliBrief),
            latestUtterance: "We should start this herbal course right away without blood tests."
        )
        XCTAssertEqual(
            AdvocatePromptBuilder.effectiveCalloutLanguage(
                brief: explicitBengaliBrief,
                latestUtterance: "We should start this herbal course right away."
            ),
            .bengali
        )
        XCTAssertTrue(explicitMessages[0].content.contains("Bengali (বাংলা)"))

        let autoBrief = AdvocateBrief(
            counterparty: "Practitioner",
            goal: "Safe care",
            calloutLanguage: .auto,
            preset: .medical
        )
        let bengaliUtterance = "আমরা আজকে কোনো পরীক্ষা ছাড়াই রক্ত জোঁক থেরাপি শুরু করতে পারি।"
        let autoBengaliMessages = AdvocatePromptBuilder.buildMessages(
            state: AdvocateSessionState(brief: autoBrief),
            latestUtterance: bengaliUtterance
        )
        XCTAssertEqual(
            AdvocatePromptBuilder.effectiveCalloutLanguage(brief: autoBrief, latestUtterance: bengaliUtterance),
            .bengali
        )
        XCTAssertTrue(autoBengaliMessages[0].content.contains("Bengali (বাংলা)"))
        XCTAssertTrue(autoBengaliMessages.allSatisfy { $0.images.isEmpty })

        let englishUtterance = "We can review your blood test results next week."
        let autoEnglishMessages = AdvocatePromptBuilder.buildMessages(
            state: AdvocateSessionState(brief: autoBrief),
            latestUtterance: englishUtterance
        )
        XCTAssertEqual(
            AdvocatePromptBuilder.effectiveCalloutLanguage(brief: autoBrief, latestUtterance: englishUtterance),
            .english
        )
        XCTAssertTrue(autoEnglishMessages[0].content.contains("plain English"))
        XCTAssertFalse(autoEnglishMessages[0].content.contains("natural Bengali (বাংলা) script"))

        let explicitEnglishBrief = AdvocateBrief(
            counterparty: "Practitioner",
            goal: "Safe care",
            calloutLanguage: .english,
            preset: .medical
        )
        XCTAssertEqual(
            AdvocatePromptBuilder.effectiveCalloutLanguage(brief: explicitEnglishBrief, latestUtterance: bengaliUtterance),
            .english
        )
    }

    func testPresetsBriefConfigurationAndCodableRoundTrip() throws {
        XCTAssertEqual(AdvocatePreset.allCases, [.medical, .negotiation, .technical, .custom])
        XCTAssertFalse(AdvocatePreset.medical.exampleGoal.isEmpty)
        XCTAssertFalse(AdvocatePreset.negotiation.exampleGoal.isEmpty)
        XCTAssertFalse(AdvocatePreset.technical.exampleGoal.isEmpty)
        XCTAssertTrue(AdvocatePreset.custom.exampleGoal.isEmpty)

        XCTAssertFalse(AdvocateBrief().isConfigured)
        XCTAssertFalse(AdvocateBrief(counterparty: "   ", goal: "\n").isConfigured)
        XCTAssertTrue(AdvocateBrief(counterparty: "Vendor").isConfigured)
        XCTAssertTrue(AdvocateBrief(goal: "Verify pricing").isConfigured)

        let brief = AdvocateBrief(
            counterparty: "Sales rep",
            goal: AdvocatePreset.negotiation.exampleGoal,
            backgroundNotes: "Budget cap is $10k",
            calloutLanguage: .auto,
            preset: .negotiation
        )
        let encodedBrief = try JSONEncoder().encode(brief)
        let decodedBrief = try JSONDecoder().decode(AdvocateBrief.self, from: encodedBrief)
        XCTAssertEqual(decodedBrief, brief)

        let eval = AdvocateEvaluation(
            action: .contradiction,
            severity: .high,
            claimSummary: "Total jumped from $8k to $12k",
            verdictBadge: "Price conflict",
            askPrompt: "Pause & ask: Earlier you quoted $8k—what added $4k?",
            visualMark: .warningBox,
            claimToRecord: "Revised total quote to $12k"
        )
        let encodedEval = try JSONEncoder().encode(eval)
        let decodedEval = try JSONDecoder().decode(AdvocateEvaluation.self, from: encodedEval)
        XCTAssertEqual(decodedEval, eval)

        // Verify exact snake_case wire keys
        let wireObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedEval) as? [String: Any])
        XCTAssertEqual(wireObject["claim_summary"] as? String, eval.claimSummary)
        XCTAssertEqual(wireObject["verdict_badge"] as? String, eval.verdictBadge)
        XCTAssertEqual(wireObject["ask_prompt"] as? String, eval.askPrompt)
        XCTAssertEqual(wireObject["visual_mark"] as? String, "warning_box")
        XCTAssertEqual(wireObject["claim_to_record"] as? String, eval.claimToRecord)
    }

    // MARK: - TASK-54: Silent Answer Cue Core

    func testAdvocateModeMetadataAndBackwardCompatibleBriefDecoding() throws {
        XCTAssertEqual(AdvocateMode.allCases, [.coach, .answerCue, .hybrid])

        XCTAssertEqual(AdvocateMode.coach.displayName, "Coach")
        XCTAssertEqual(AdvocateMode.coach.shortLabel, "Coach")
        XCTAssertEqual(AdvocateMode.coach.subtitle, "Flags unusual claims, contradictions & clarifying questions")

        XCTAssertEqual(AdvocateMode.answerCue.displayName, "Answer Cue")
        XCTAssertEqual(AdvocateMode.answerCue.shortLabel, "Answer")
        XCTAssertEqual(AdvocateMode.answerCue.subtitle, "Snappy silent talking points for questions asked to you")

        XCTAssertEqual(AdvocateMode.hybrid.displayName, "Both")
        XCTAssertEqual(AdvocateMode.hybrid.shortLabel, "Both")
        XCTAssertEqual(AdvocateMode.hybrid.subtitle, "Answers incoming questions & flags risky claims")

        // Default mode is .coach
        XCTAssertEqual(AdvocateBrief().mode, .coach)

        // Legacy JSON without "mode" decodes cleanly with mode = .coach
        let legacyBriefJSON = """
        {
          "counterparty": "Clinic specialist",
          "goal": "Safe care",
          "backgroundNotes": "No prior labs",
          "calloutLanguage": "auto",
          "preset": "medical"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AdvocateBrief.self, from: legacyBriefJSON)
        XCTAssertEqual(decodedLegacy.mode, .coach)
        XCTAssertEqual(decodedLegacy.counterparty, "Clinic specialist")
        XCTAssertEqual(decodedLegacy.preset, .medical)

        // Round-trip with explicit answerCue / hybrid modes
        for mode in AdvocateMode.allCases {
            let brief = AdvocateBrief(
                counterparty: "Interviewer",
                goal: "Answer clearly",
                backgroundNotes: "Systems role",
                calloutLanguage: .auto,
                preset: .technical,
                mode: mode
            )
            let data = try JSONEncoder().encode(brief)
            let roundTripped = try JSONDecoder().decode(AdvocateBrief.self, from: data)
            XCTAssertEqual(roundTripped, brief)
            XCTAssertEqual(roundTripped.mode, mode)
        }
    }

    func testAdvocateEvaluationBackwardCompatibleDecodingAndAnswerDefaults() throws {
        XCTAssertEqual(AdvocateVisualMark.defaultMark(for: .answer), .answerCard)
        XCTAssertEqual(AdvocateVisualMark.answerCard.rawValue, "answer_card")

        // Legacy JSON without "answer_bullets" decodes cleanly with answerBullets = []
        let legacyEvalJSON = """
        {
          "action": "caution",
          "severity": "high",
          "claim_summary": "Unusual therapy before diagnosis",
          "verdict_badge": "High caution",
          "ask_prompt": "Pause & ask: Why before labs?",
          "visual_mark": "warning_box",
          "claim_to_record": "Suggested therapy before labs"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AdvocateEvaluation.self, from: legacyEvalJSON)
        XCTAssertEqual(decodedLegacy.action, .caution)
        XCTAssertEqual(decodedLegacy.answerBullets, [])

        // Answer evaluation round-trip & wire format
        let answerEval = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "How V8 Runs JS",
            verdictBadge: "ANSWER CUE",
            askPrompt: "V8 parses JS to bytecode and JIT-compiles hot functions.",
            answerBullets: [
                "Parses JS into an AST",
                "Ignition runs bytecode immediately",
                "TurboFan JIT-compiles hot paths"
            ]
        )
        XCTAssertEqual(answerEval.visualMark, .answerCard)
        let encoded = try JSONEncoder().encode(answerEval)
        let decoded = try JSONDecoder().decode(AdvocateEvaluation.self, from: encoded)
        XCTAssertEqual(decoded, answerEval)

        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(wire["action"] as? String, "answer")
        XCTAssertEqual(wire["visual_mark"] as? String, "answer_card")
        XCTAssertEqual(wire["answer_bullets"] as? [String], answerEval.answerBullets)

        // AdvocateResponseParser supports "answer" action and snake/camel answerBullets
        let rawJSON = """
        {
          "action": "answer",
          "claim_summary": "Acme Tenure",
          "verdict_badge": "ANSWER CUE",
          "ask_prompt": "I worked at Acme from 2021 to 2024.",
          "answer_bullets": ["Acme Corp: 2021–2024", "Led platform migration"]
        }
        """
        let parsed = try XCTUnwrap(AdvocateResponseParser.parse(rawJSON))
        XCTAssertEqual(parsed.action, .answer)
        XCTAssertEqual(parsed.severity, .medium)
        XCTAssertEqual(parsed.visualMark, .answerCard)
        XCTAssertEqual(parsed.answerBullets, ["Acme Corp: 2021–2024", "Led platform migration"])

        let camelJSON = #"{"action":"answer","claimSummary":"Event Loop","answerBullets":["Call stack","Microtasks"]}"#
        let parsedCamel = try XCTUnwrap(AdvocateResponseParser.parse(camelJSON))
        XCTAssertEqual(parsedCamel.action, .answer)
        XCTAssertEqual(parsedCamel.answerBullets, ["Call stack", "Microtasks"])
    }

    func testNoiseGateLooksLikeQuestionAndModeFiltering() {
        let questionPositives = [
            "How does a JS engine work?",
            "how does a js engine work",
            "What years were you at Acme",
            "What’s the difference between TCP and UDP",
            "Can you explain the event loop",
            "Walk me through your deployment pipeline",
            "Tell me about your work at Acme",
            "Do you remember what year you graduated",
            "Which database scales better here",
            "Who is on call tonight",
            "How long did the migration take",
            "JS engine কিভাবে কাজ করে?",
            "JS engine কীভাবে কাজ করে",
            "তুমি কবে Acme-এ কাজ করেছিলে",
            "এটা কোথায় রাখা আছে",
            "বলো তো ইভেন্ট লুপ কী করে",
            "জানেন কি এটা কেন হলো",
            "Full-width question mark？"
        ]
        for sample in questionPositives {
            XCTAssertTrue(
                AdvocateNoiseGate.looksLikeQuestion(sample),
                "Expected looksLikeQuestion = true for: \(sample)"
            )
        }

        let questionNegatives = [
            "",
            "[BLANK_AUDIO]",
            "yeah okay sure",
            "Nice weather today",
            "We shipped version two yesterday",
            "I like sandwiches for lunch",
            // Ensure Bengali word "কোনো" does not falsely match whole-word "কোন"
            "আমরা আজকে রক্ত জোঁক থেরাপি শুরু করতে পারি কোনো পরীক্ষা ছাড়াই।"
        ]
        for sample in questionNegatives {
            XCTAssertFalse(
                AdvocateNoiseGate.looksLikeQuestion(sample),
                "Expected looksLikeQuestion = false for: \(sample)"
            )
        }

        // Short questions pass in .answerCue and .hybrid even when .coach rejects them
        let shortQuestions = [
            "How does JS work?",
            "What is JS?",
            "What years at Acme?",
            "JS engine কিভাবে কাজ করে?"
        ]
        for sample in shortQuestions {
            XCTAssertTrue(
                AdvocateNoiseGate.shouldEvaluate(sample, mode: .answerCue),
                "Expected .answerCue to pass: \(sample)"
            )
            XCTAssertTrue(
                AdvocateNoiseGate.shouldEvaluate(sample, mode: .hybrid),
                "Expected .hybrid to pass: \(sample)"
            )
        }
        XCTAssertFalse(AdvocateNoiseGate.shouldEvaluate("What is JS?", mode: .coach))

        // Implicit 4+ content-word prompts pass in .answerCue
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("explain event loop in JavaScript", mode: .answerCue))
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("tell me about your work at Acme", mode: .answerCue))

        // Pure backchannels, greetings, and 1-word questions stay blocked in all modes
        let alwaysDropped = [
            "[BLANK_AUDIO]",
            "yeah",
            "huh?",
            "what?",
            "really?",
            "how are you?",
            "হ্যাঁ",
            "ঠিক আছে",
            "Nice weather today"
        ]
        for mode in AdvocateMode.allCases {
            for sample in alwaysDropped {
                XCTAssertFalse(
                    AdvocateNoiseGate.shouldEvaluate(sample, mode: mode),
                    "Expected \(mode) to drop: \(sample)"
                )
            }
        }

        // 3-word clinical claim passes .coach & .hybrid, skipped by .answerCue (not a question, <4 words)
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("Try leech therapy", mode: .coach))
        XCTAssertFalse(AdvocateNoiseGate.shouldEvaluate("Try leech therapy", mode: .answerCue))
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("Try leech therapy", mode: .hybrid))

        // Near-duplicates are still dropped in .answerCue and .hybrid
        XCTAssertFalse(
            AdvocateNoiseGate.shouldEvaluate(
                "How does a JavaScript engine work?",
                previousEvaluatedText: "how does a javascript engine work",
                mode: .answerCue
            )
        )
        XCTAssertFalse(
            AdvocateNoiseGate.shouldEvaluate(
                "How does a JavaScript engine work?",
                previousEvaluatedText: "how does a javascript engine work",
                mode: .hybrid
            )
        )
    }

    func testSessionStateAnswerActionBypassesCooldownPinsAndCapsAtFive() throws {
        var state = AdvocateSessionState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let first = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Routine intake note",
            verdictBadge: "Standard"
        )
        let firstCard = try XCTUnwrap(state.apply(first, now: t0))
        XCTAssertFalse(firstCard.pinned)

        // 1 second later (inside 5s cooldown): .answer bypasses cooldown and is pinned
        let ans1 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "JS Engine Overview",
            verdictBadge: "ANSWER CUE",
            askPrompt: "JS engines parse to bytecode then JIT-compile hot loops.",
            answerBullets: ["Parse to AST", "Bytecode interpreter", "Optimizing JIT"]
        )
        let card1 = try XCTUnwrap(state.apply(ans1, now: t0.addingTimeInterval(1.0)))
        XCTAssertTrue(card1.pinned)
        XCTAssertNil(card1.expiresAt)
        XCTAssertEqual(card1.evaluation.visualMark, .answerCard)

        // Rapid follow-up questions 1s apart all bypass cooldown and stay pinned
        let ans2 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "Event Loop",
            verdictBadge: "ANSWER CUE",
            answerBullets: ["Call stack runs sync", "Microtasks drain before macrotasks"]
        )
        let card2 = try XCTUnwrap(state.apply(ans2, now: t0.addingTimeInterval(2.0)))
        XCTAssertTrue(card2.pinned)

        let ans3 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "Acme Years",
            verdictBadge: "ANSWER CUE",
            answerBullets: ["Acme Corp: 2021–2024"]
        )
        let card3 = try XCTUnwrap(state.apply(ans3, now: t0.addingTimeInterval(3.0)))

        let ans4 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "Closure Memory",
            verdictBadge: "ANSWER CUE",
            answerBullets: ["Lexical scope captured on heap"]
        )
        let card4 = try XCTUnwrap(state.apply(ans4, now: t0.addingTimeInterval(4.0)))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)

        // 6th card evicts unpinned `first` first, keeping all 5 pinned answer cards
        let ans5 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "Async Await",
            verdictBadge: "ANSWER CUE",
            answerBullets: ["Syntactic sugar over Promises"]
        )
        let card5 = try XCTUnwrap(state.apply(ans5, now: t0.addingTimeInterval(5.0)))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)
        XCTAssertEqual(state.activeCallouts.map(\.id), [card5.id, card4.id, card3.id, card2.id, card1.id])

        // 7th card evicts oldest medium answer card (`card1`), keeping max 5
        let ans6 = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "WeakMap GC",
            verdictBadge: "ANSWER CUE",
            answerBullets: ["Keys held weakly for garbage collection"]
        )
        let card6 = try XCTUnwrap(state.apply(ans6, now: t0.addingTimeInterval(6.0)))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)
        XCTAssertEqual(state.activeCallouts.map(\.id), [card6.id, card5.id, card4.id, card3.id, card2.id])

        // Answer cards do not expire over time
        state.pruneExpiredCallouts(now: t0.addingTimeInterval(120.0))
        XCTAssertEqual(state.activeCallouts.count, AdvocateSessionState.maxActiveCallouts)
    }

    func testAnswerCuePromptBuilderEnglishBengaliAndPersonalFacts() {
        let brief = AdvocateBrief(
            counterparty: "Hiring manager",
            goal: "Clear, concise answers",
            backgroundNotes: "Staff systems interview",
            calloutLanguage: .auto,
            preset: .technical,
            mode: .answerCue
        )
        var state = AdvocateSessionState(brief: brief)
        state.appendTurn(AdvocateTranscriptTurn(speakerLabel: "other", text: "Let's dive into your background."))

        let facts = "Acme Corp: Senior Engineer, 2021–2024\nAllergies: Penicillin"
        let enMessages = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "What years were you at Acme?",
            personalFacts: facts
        )
        XCTAssertEqual(enMessages.count, 2)
        XCTAssertEqual(enMessages[0].role, "system")
        XCTAssertEqual(enMessages[1].role, "user")
        XCTAssertTrue(enMessages.allSatisfy { $0.images.isEmpty })
        XCTAssertTrue(enMessages[0].content.contains("NOOP"))
        XCTAssertTrue(enMessages[0].content.contains("TITLE:"))
        XCTAssertTrue(enMessages[0].content.contains("SAY:"))
        XCTAssertTrue(enMessages[0].content.contains("NEVER invent, guess, or hallucinate"))
        XCTAssertTrue(enMessages[0].content.contains("Not in your notes"))
        XCTAssertTrue(enMessages[1].content.contains("PERSONAL FACTS (LOCAL):"))
        XCTAssertTrue(enMessages[1].content.contains("Acme Corp: Senior Engineer, 2021–2024"))
        XCTAssertTrue(enMessages[1].content.contains("Staff systems interview"))
        XCTAssertTrue(enMessages[1].content.contains("What years were you at Acme?"))

        // Bengali auto-detection keeps ASCII prefixes while instructing Bengali script values
        let bnMessages = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "জাভাস্ক্রিপ্ট ইঞ্জিন কিভাবে কাজ করে?",
            personalFacts: ""
        )
        XCTAssertTrue(bnMessages.allSatisfy { $0.images.isEmpty })
        XCTAssertTrue(bnMessages[0].content.contains("Bengali (বাংলা)"))
        XCTAssertTrue(bnMessages[0].content.contains("TITLE:"))
        XCTAssertTrue(bnMessages[0].content.contains("NOOP"))
        XCTAssertTrue(bnMessages[1].content.contains("PERSONAL FACTS (LOCAL):\n(none provided)"))

        // Coach buildMessages also injects PERSONAL FACTS only when non-empty
        let coachWithoutFacts = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "We should sign the contract today."
        )
        XCTAssertFalse(coachWithoutFacts[1].content.contains("PERSONAL FACTS (LOCAL):"))

        let coachWithFacts = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "We should start penicillin today.",
            personalFacts: facts
        )
        XCTAssertTrue(coachWithFacts[1].content.contains("PERSONAL FACTS (LOCAL):\n\(facts)"))
    }

    func testAnswerCueStreamParserNoopHoldbackStreamingAndFinalize() throws {
        // Empty, thinking, and ambiguous short prefixes hold back (return nil)
        XCTAssertNil(AnswerCueStreamParser.parsePartial(""))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("   \n "))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("<th"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("<think>deciding if this is a question"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("N"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("NO"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("NOO"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("TITL"))
        XCTAssertNil(AnswerCueStreamParser.parsePartial("TITLE: "))

        // Complete NOOP variants
        for rawNoop in ["NOOP", "noop", "NOOP.", "  NOOP\n", "<think>small talk</think>\nNOOP", "```text\nNOOP\n```"] {
            let partial = try XCTUnwrap(AnswerCueStreamParser.parsePartial(rawNoop), "Expected NOOP cue for \(rawNoop)")
            XCTAssertTrue(partial.isNoop)
            XCTAssertFalse(partial.hasRenderableContent)

            let finalized = try XCTUnwrap(AnswerCueStreamParser.finalize(rawNoop), "Expected finalized .noop for \(rawNoop)")
            XCTAssertEqual(finalized.action, .noop)
            XCTAssertEqual(finalized.visualMark, .none)
            XCTAssertEqual(finalized.answerBullets, [])
        }

        // Incremental streaming of TITLE -> bullets -> SAY + markdown bold stripping
        let step1 = try XCTUnwrap(AnswerCueStreamParser.parsePartial("TITLE: **JS Engine**"))
        XCTAssertFalse(step1.isNoop)
        XCTAssertTrue(step1.isPartial)
        XCTAssertTrue(step1.hasRenderableContent)
        XCTAssertEqual(step1.title, "JS Engine")
        XCTAssertEqual(step1.bullets, [])
        XCTAssertNil(step1.sayLine)

        let step2Raw = """
        <think>quick technical points</think>
        TITLE: **JS Engine**
        - **Parses** source into an AST
        • Compiles AST to bytecode in interpreter
        * Optimizes hot paths with JIT compiler
        4. Uses hidden classes for fast property access
        5. Extra fifth bullet should be capped
        SAY: **Modern JS engines** parse code into bytecode and JIT-compile hot loops.
        """
        let step2 = try XCTUnwrap(AnswerCueStreamParser.parsePartial(step2Raw))
        XCTAssertEqual(step2.title, "JS Engine")
        XCTAssertEqual(step2.bullets, [
            "Parses source into an AST",
            "Compiles AST to bytecode in interpreter",
            "Optimizes hot paths with JIT compiler",
            "Uses hidden classes for fast property access"
        ])
        XCTAssertEqual(step2.sayLine, "Modern JS engines parse code into bytecode and JIT-compile hot loops.")

        let finalized = try XCTUnwrap(AnswerCueStreamParser.finalize(step2Raw))
        XCTAssertEqual(finalized.action, .answer)
        XCTAssertEqual(finalized.severity, .medium)
        XCTAssertEqual(finalized.claimSummary, "JS Engine")
        XCTAssertEqual(finalized.verdictBadge, "ANSWER CUE")
        XCTAssertEqual(finalized.askPrompt, "Modern JS engines parse code into bytecode and JIT-compile hot loops.")
        XCTAssertEqual(finalized.visualMark, .answerCard)
        XCTAssertEqual(finalized.answerBullets.count, 4)

        // Bengali content after ASCII prefixes
        let bnRaw = """
        TITLE: জাভাস্ক্রিপ্ট ইঞ্জিন
        - কোড পার্স করে বাইটকোড তৈরি করে
        - হট ফাংশনগুলো JIT কম্পাইল করে
        SAY: জাভাস্ক্রিপ্ট ইঞ্জিন প্রথমে বাইটকোড চালায়, তারপর দ্রুত চালানোর জন্য JIT কম্পাইল করে।
        """
        let bnFinal = try XCTUnwrap(AnswerCueStreamParser.finalize(bnRaw))
        XCTAssertEqual(bnFinal.action, .answer)
        XCTAssertEqual(bnFinal.claimSummary, "জাভাস্ক্রিপ্ট ইঞ্জিন")
        XCTAssertEqual(bnFinal.answerBullets, [
            "কোড পার্স করে বাইটকোড তৈরি করে",
            "হট ফাংশনগুলো JIT কম্পাইল করে"
        ])
        XCTAssertEqual(bnFinal.askPrompt, "জাভাস্ক্রিপ্ট ইঞ্জিন প্রথমে বাইটকোড চালায়, তারপর দ্রুত চালানোর জন্য JIT কম্পাইল করে।")

        // Graceful fallback on unformatted plain-text model output
        XCTAssertNil(AnswerCueStreamParser.parsePartial("Short"))
        let plainPartial = try XCTUnwrap(
            AnswerCueStreamParser.parsePartial("V8 parses JavaScript into bytecode and JIT-compiles hot functions.")
        )
        XCTAssertEqual(plainPartial.title, "")
        XCTAssertEqual(plainPartial.bullets, ["V8 parses JavaScript into bytecode and JIT-compiles hot functions."])

        let plainFinal = try XCTUnwrap(
            AnswerCueStreamParser.finalize("V8 parses JavaScript into bytecode and JIT-compiles hot functions.")
        )
        XCTAssertEqual(plainFinal.action, .answer)
        XCTAssertEqual(plainFinal.verdictBadge, "ANSWER CUE")
        XCTAssertEqual(plainFinal.visualMark, .answerCard)
        XCTAssertEqual(plainFinal.answerBullets, ["V8 parses JavaScript into bytecode and JIT-compiles hot functions."])

        // Title-only output finalizes cleanly
        let titleOnly = try XCTUnwrap(AnswerCueStreamParser.finalize("TITLE: Not in your notes"))
        XCTAssertEqual(titleOnly.action, .answer)
        XCTAssertEqual(titleOnly.claimSummary, "Not in your notes")
        XCTAssertEqual(titleOnly.answerBullets, [])
        XCTAssertNil(titleOnly.askPrompt)
        XCTAssertEqual(titleOnly.cueMove, .answer)
        XCTAssertEqual(titleOnly.verdictBadge, "ANSWER CUE")
    }

    func testAnswerCueMoveBadgesAliasesAndEvaluationCodable() throws {
        XCTAssertEqual(
            AnswerCueMove.allCases,
            [.answer, .staySilent, .pause, .slowDown, .askBack, .reframe]
        )

        XCTAssertEqual(AnswerCueMove.answer.badgeLabel, "ANSWER CUE")
        XCTAssertEqual(AnswerCueMove.staySilent.badgeLabel, "STAY SILENT")
        XCTAssertEqual(AnswerCueMove.pause.badgeLabel, "PAUSE · TAKE A BEAT")
        XCTAssertEqual(AnswerCueMove.slowDown.badgeLabel, "SLOW DOWN")
        XCTAssertEqual(AnswerCueMove.askBack.badgeLabel, "ASK BACK")
        XCTAssertEqual(AnswerCueMove.reframe.badgeLabel, "REFRAME / DEFER")

        let expectedAliases: [(String, AnswerCueMove)] = [
            ("ANSWER", .answer),
            ("direct", .answer),
            ("direct-answer", .answer),
            ("answer cue", .answer),
            ("STAY_SILENT", .staySilent),
            ("stay silent", .staySilent),
            ("silent", .staySilent),
            ("silence", .staySilent),
            ("no_response", .staySilent),
            ("dont-respond", .staySilent),
            ("don’t respond", .staySilent),
            ("hold", .staySilent),
            ("hold silence", .staySilent),
            ("PAUSE", .pause),
            ("take a beat", .pause),
            ("wait", .pause),
            ("SLOW_DOWN", .slowDown),
            ("slow", .slowDown),
            ("slow-response", .slowDown),
            ("measured", .slowDown),
            ("ASK_BACK", .askBack),
            ("question back", .askBack),
            ("clarify", .askBack),
            ("flip", .askBack),
            ("ask", .askBack),
            ("REFRAME", .reframe),
            ("defer", .reframe),
            ("pivot", .reframe),
            ("deflect", .reframe),
            ("different response", .reframe)
        ]
        for (raw, expected) in expectedAliases {
            XCTAssertEqual(AnswerCueMove.parse(raw), expected, "Alias '\(raw)' should parse as \(expected)")
        }
        XCTAssertNil(AnswerCueMove.parse(""))
        XCTAssertNil(AnswerCueMove.parse("   "))
        XCTAssertNil(AnswerCueMove.parse("unknown_move"))

        // Backward-compatible decoding without "cue_move" yields nil
        let legacyJSON = """
        {
          "action": "answer",
          "severity": "medium",
          "claim_summary": "Event Loop",
          "verdict_badge": "ANSWER CUE",
          "visual_mark": "answer_card",
          "answer_bullets": ["Call stack", "Microtasks"]
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AdvocateEvaluation.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.cueMove)

        // Codable round-trip with cue_move wire key
        let evalWithMove = AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: "Salary Trap",
            verdictBadge: AnswerCueMove.askBack.badgeLabel,
            askPrompt: "What range is budgeted for this level?",
            answerBullets: ["Don't anchor first", "Ask for their band"],
            cueMove: .askBack
        )
        let encoded = try JSONEncoder().encode(evalWithMove)
        let decoded = try JSONDecoder().decode(AdvocateEvaluation.self, from: encoded)
        XCTAssertEqual(decoded, evalWithMove)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(wire["cue_move"] as? String, "ask_back")

        // AdvocateResponseParser parses snake_case & camelCase cueMove
        let snakeParsed = try XCTUnwrap(
            AdvocateResponseParser.parse(#"{"action":"answer","claim_summary":"Hold Silence","cue_move":"stay_silent"}"#)
        )
        XCTAssertEqual(snakeParsed.cueMove, .staySilent)

        let camelParsed = try XCTUnwrap(
            AdvocateResponseParser.parse(#"{"action":"answer","claimSummary":"Take a Beat","cueMove":"take a beat"}"#)
        )
        XCTAssertEqual(camelParsed.cueMove, .pause)
    }

    func testAnswerCueStreamParserTacticalMovesHoldbackAndPromptGuidance() throws {
        // Hold back partial MOVE header prefixes and MOVE-only line before content arrives
        for prefix in ["M", "MO", "MOV", "MOVE", "MOVE:", "MOVE: STAY_SILENT", "MOVE: PAUSE\n"] {
            XCTAssertNil(
                AnswerCueStreamParser.parsePartial(prefix),
                "Expected partial holdback for '\(prefix)'"
            )
        }

        // STAY_SILENT omits SAY even if a model emitted one
        let staySilentRaw = """
        MOVE: STAY_SILENT
        TITLE: Pressure Trap — Hold Silence
        - They are using awkward silence to force a concession
        - Let them fill the silence first
        SAY: I guess we could drop the price.
        """
        let stayPartial = try XCTUnwrap(AnswerCueStreamParser.parsePartial(staySilentRaw))
        XCTAssertEqual(stayPartial.move, .staySilent)
        XCTAssertEqual(stayPartial.title, "Pressure Trap — Hold Silence")
        XCTAssertNil(stayPartial.sayLine)

        let stayFinal = try XCTUnwrap(AnswerCueStreamParser.finalize(staySilentRaw))
        XCTAssertEqual(stayFinal.action, .answer)
        XCTAssertEqual(stayFinal.cueMove, .staySilent)
        XCTAssertEqual(stayFinal.verdictBadge, "STAY SILENT")
        XCTAssertNil(stayFinal.askPrompt)
        XCTAssertEqual(stayFinal.answerBullets.count, 2)

        // PAUSE, SLOW_DOWN, ASK_BACK, REFRAME streaming & finalization
        let cases: [(raw: String, move: AnswerCueMove, say: String?)] = [
            (
                """
                MOVE: PAUSE
                TITLE: Loaded Question — Take a Beat
                - Pause 2–3 seconds before replying
                - Keep tone calm and factual
                SAY: none
                """,
                .pause,
                nil
            ),
            (
                """
                MOVE: SLOW_DOWN
                TITLE: Multi-Part Question
                - Split into timeline vs scope
                - Confirm scope before committing
                SAY: Let's separate timeline from scope so I give you an accurate answer.
                """,
                .slowDown,
                "Let's separate timeline from scope so I give you an accurate answer."
            ),
            (
                """
                MOVE: ASK_BACK
                TITLE: Premature Budget Anchor
                - Flip back to clarify requirements first
                SAY: What outcomes are you targeting before we size the budget?
                """,
                .askBack,
                "What outcomes are you targeting before we size the budget?"
            ),
            (
                """
                MOVE: REFRAME
                TITLE: False Premise — Defer Cleanly
                - Don't accept the binary framing
                - Offer to verify exact numbers offline
                SAY: -
                """,
                .reframe,
                nil
            ),
            (
                """
                MOVE: REFRAME
                TITLE: Verify First
                - Check contract clause before confirming
                SAY: null
                """,
                .reframe,
                nil
            )
        ]

        for item in cases {
            let partial = try XCTUnwrap(AnswerCueStreamParser.parsePartial(item.raw))
            XCTAssertEqual(partial.move, item.move)
            XCTAssertEqual(partial.sayLine, item.say)

            let final = try XCTUnwrap(AnswerCueStreamParser.finalize(item.raw))
            XCTAssertEqual(final.action, .answer)
            XCTAssertEqual(final.cueMove, item.move)
            XCTAssertEqual(final.verdictBadge, item.move.badgeLabel)
            XCTAssertEqual(final.askPrompt, item.say)
            XCTAssertEqual(final.visualMark, .answerCard)
        }

        // Prompt guidance teaches all 6 tactical moves in both EN and BN
        let state = AdvocateSessionState(brief: AdvocateBrief(calloutLanguage: .auto, mode: .answerCue))
        let enPrompt = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "Can you commit to that discount right now?"
        )[0].content
        for moveToken in ["MOVE:", "ANSWER", "STAY_SILENT", "PAUSE", "SLOW_DOWN", "ASK_BACK", "REFRAME", "NOOP"] {
            XCTAssertTrue(enPrompt.contains(moveToken), "EN prompt missing \(moveToken)")
        }

        let bnPrompt = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "আপনি কি এখনই দাম কমাবেন?"
        )[0].content
        for moveToken in ["MOVE:", "ANSWER", "STAY_SILENT", "PAUSE", "SLOW_DOWN", "ASK_BACK", "REFRAME", "NOOP", "Bengali (বাংলা)"] {
            XCTAssertTrue(bnPrompt.contains(moveToken), "BN prompt missing \(moveToken)")
        }
    }

    // MARK: - TASK-55: User-Facing Reasoning, 60s Ephemeral Lifetime & 5-Card Cap

    func testAdvocateEvaluationReasoningCodableAndParserAliases() throws {
        // Backward-compatible Codable decode without "reasoning" yields nil
        let legacyJSON = """
        {
          "action": "caution",
          "severity": "high",
          "claim_summary": "Prescribed penicillin and oxycodone before diagnosis",
          "verdict_badge": "No diagnosis yet",
          "ask_prompt": "Pause & ask: Why prescribe these before checking allergies or diagnosing?",
          "visual_mark": "warning_box"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AdvocateEvaluation.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.reasoning)

        // Codable round-trip with "reasoning" wire key
        let withReasoning = AdvocateEvaluation(
            action: .caution,
            severity: .high,
            claimSummary: "Recommended penicillin and oxycodone before diagnosis",
            verdictBadge: "High clinical risk",
            askPrompt: "Pause & ask: Why prescribe an antibiotic and opioid before taking my history or diagnosing?",
            visualMark: .warningBox,
            claimToRecord: "Recommended penicillin + oxycodone without diagnosis",
            reasoning: "Oxycodone carries serious dependence and overdose risks, and penicillin can trigger severe anaphylaxis if allergies weren't checked—prescribing both without an exam or diagnosis violates basic standard of care."
        )
        let encoded = try JSONEncoder().encode(withReasoning)
        let decoded = try JSONDecoder().decode(AdvocateEvaluation.self, from: encoded)
        XCTAssertEqual(decoded, withReasoning)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(wire["reasoning"] as? String, withReasoning.reasoning)

        // AdvocateResponseParser supports reasoning + natural aliases
        let aliasPayloads: [(key: String, text: String)] = [
            ("reasoning", "Prescribing opioids without a diagnosis risks dependence and overdose."),
            ("explanation", "Penicillin without an allergy screen risks severe anaphylaxis."),
            ("why_it_matters", "Antibiotics without confirming bacterial infection fuel resistance."),
            ("whyItMatters", "Missing baseline vitals before prescribing high-risk medication."),
            ("user_explanation", "No history or diagnostic criteria were established first."),
            ("userExplanation", "Standard of care requires diagnosis and allergy check first.")
        ]
        for (key, expectedText) in aliasPayloads {
            let raw = """
            {
              "action": "caution",
              "severity": "high",
              "claim_summary": "Pre-diagnosis prescription",
              "verdict_badge": "Clinical red flag",
              "\(key)": "\(expectedText)"
            }
            """
            let parsed = try XCTUnwrap(AdvocateResponseParser.parse(raw), "Failed to parse alias \(key)")
            XCTAssertEqual(parsed.reasoning, expectedText, "Alias \(key) should populate reasoning")
        }
    }

    func testCoachPromptSeparatesUserReasoningFromCounterpartyAskPromptInEnglishAndBengali() {
        let enBrief = AdvocateBrief(
            counterparty: "Clinician",
            goal: AdvocatePreset.medical.exampleGoal,
            calloutLanguage: .english,
            preset: .medical
        )
        let enSystem = AdvocatePromptBuilder.buildMessages(
            state: AdvocateSessionState(brief: enBrief),
            latestUtterance: "Let's start you on penicillin and oxycodone right away."
        )[0].content

        XCTAssertTrue(enSystem.contains("FOR THE USER THEMSELVES"))
        XCTAssertTrue(enSystem.contains("WHAT TO SAY OUT LOUD TO THE COUNTERPARTY"))
        XCTAssertTrue(enSystem.contains("ACTION:"))
        XCTAssertTrue(enSystem.contains("WHY:"))
        XCTAssertTrue(enSystem.contains("ASK:"))
        XCTAssertTrue(enSystem.contains("NOOP"))
        XCTAssertTrue(enSystem.contains("oxycodone"))
        XCTAssertTrue(enSystem.contains("penicillin"))
        XCTAssertTrue(enSystem.contains("`SUMMARY:`, `BADGE:`, `WHY:`, and `ASK:`"))
        XCTAssertTrue(enSystem.contains("plain English"))

        let bnBrief = AdvocateBrief(
            counterparty: "ডাক্তার",
            goal: "নিরাপদ চিকিৎসা",
            calloutLanguage: .bengali,
            preset: .medical
        )
        let bnSystem = AdvocatePromptBuilder.buildMessages(
            state: AdvocateSessionState(brief: bnBrief),
            latestUtterance: "কোনো পরীক্ষা ছাড়াই এখনই পেনিসিলিন আর অক্সিকোডন শুরু করুন।"
        )[0].content

        XCTAssertTrue(bnSystem.contains("FOR THE USER THEMSELVES"))
        XCTAssertTrue(bnSystem.contains("WHAT TO SAY OUT LOUD TO THE COUNTERPARTY"))
        XCTAssertTrue(bnSystem.contains("ACTION:"))
        XCTAssertTrue(bnSystem.contains("WHY:"))
        XCTAssertTrue(bnSystem.contains("ASK:"))
        XCTAssertTrue(bnSystem.contains("Bengali (বাংলা)"))
    }

    func testSessionStateSixtySecondEphemeralLifetimeMediumVerifyPinningAndFiveCardCap() throws {
        XCTAssertEqual(AdvocateSessionState.ephemeralCalloutLifetimeSeconds, 60.0)
        XCTAssertEqual(AdvocateSessionState.maxActiveCallouts, 5)

        var state = AdvocateSessionState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Medium verify is pinned (never expires)
        let medVerify = AdvocateEvaluation(
            action: .verify,
            severity: .medium,
            claimSummary: "Quoted 95% success rate without source",
            verdictBadge: "Verify claim",
            reasoning: "Unusually high success rate with no cited clinical study or sample size."
        )
        let medVerifyCard = try XCTUnwrap(state.apply(medVerify, now: t0))
        XCTAssertTrue(medVerifyCard.pinned)
        XCTAssertNil(medVerifyCard.expiresAt)

        // Low support is ephemeral and stays alive past 45s, expiring at 60s
        let lowSupport = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Checked allergy history",
            verdictBadge: "Good step"
        )
        let tSupport = t0.addingTimeInterval(6.0)
        let lowSupportCard = try XCTUnwrap(state.apply(lowSupport, now: tSupport))
        XCTAssertFalse(lowSupportCard.pinned)
        XCTAssertEqual(lowSupportCard.expiresAt, tSupport.addingTimeInterval(60.0))

        // Low verify is also ephemeral (60s)
        let lowVerify = AdvocateEvaluation(
            action: .verify,
            severity: .low,
            claimSummary: "Follow-up in two weeks",
            verdictBadge: "Confirm date"
        )
        let lowVerifyCard = try XCTUnwrap(state.apply(lowVerify, now: t0.addingTimeInterval(12.0)))
        XCTAssertFalse(lowVerifyCard.pinned)
        XCTAssertEqual(lowVerifyCard.expiresAt, t0.addingTimeInterval(72.0))

        // Add 2 more cards to reach 5 active cards simultaneously
        let card4 = try XCTUnwrap(state.apply(
            AdvocateEvaluation(action: .caution, severity: .high, claimSummary: "Flag 4", verdictBadge: "Caution"),
            now: t0.addingTimeInterval(18.0)
        ))
        let card5 = try XCTUnwrap(state.apply(
            AdvocateEvaluation(action: .caution, severity: .high, claimSummary: "Flag 5", verdictBadge: "Caution"),
            now: t0.addingTimeInterval(24.0)
        ))
        XCTAssertEqual(state.activeCallouts.count, 5)
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == medVerifyCard.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card4.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card5.id }))

        // At tSupport + 45s (t0 + 51s): lowSupportCard is STILL alive (not expired yet!)
        state.pruneExpiredCallouts(now: tSupport.addingTimeInterval(45.0))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == lowSupportCard.id }))
        XCTAssertEqual(state.activeCallouts.count, 5)

        // At tSupport + 60s (t0 + 66s): lowSupportCard expires, while lowVerifyCard & pinned cards remain
        state.pruneExpiredCallouts(now: tSupport.addingTimeInterval(60.0))
        XCTAssertFalse(state.activeCallouts.contains(where: { $0.id == lowSupportCard.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == lowVerifyCard.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == medVerifyCard.id }))

        // At t0 + 120s: both ephemeral cards expired; pinned medium verify + high cautions remain
        state.pruneExpiredCallouts(now: t0.addingTimeInterval(120.0))
        XCTAssertEqual(state.activeCallouts.count, 3)
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == medVerifyCard.id }))
    }

    func testAdvocateBriefCaptureSystemAudioDefaultAndBackwardCompatibleDecoding() throws {
        // Default captureSystemAudio is true
        XCTAssertTrue(AdvocateBrief().captureSystemAudio)

        // Legacy JSON without "captureSystemAudio" decodes cleanly with captureSystemAudio = true
        let legacyJSON = """
        {
          "counterparty": "Doctor",
          "goal": "Safe care",
          "backgroundNotes": "",
          "calloutLanguage": "auto",
          "preset": "medical",
          "mode": "coach",
          "speakerMode": "autoFirstIsUser"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AdvocateBrief.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.captureSystemAudio)

        // Explicit captureSystemAudio = false round-trips cleanly
        let micOnlyBrief = AdvocateBrief(
            counterparty: "Clinician",
            goal: "Safe care",
            captureSystemAudio: false
        )
        let encoded = try JSONEncoder().encode(micOnlyBrief)
        let roundTripped = try JSONDecoder().decode(AdvocateBrief.self, from: encoded)
        XCTAssertEqual(roundTripped, micOnlyBrief)
        XCTAssertFalse(roundTripped.captureSystemAudio)
    }

    // MARK: - TASK-61: Streaming Coach Parser, Dual-Format Response Parsing & Lean Prompts

    func testCoachStreamParserProgressiveHoldbackStreamingAndNoopClaimPreservation() throws {
        // Hold back empty, thinking, JSON, and ambiguous short prefixes
        let holdbacks = [
            "",
            "   \n  ",
            "<th",
            "<think>checking clinical safety",
            "`",
            "``",
            "N",
            "NO",
            "NOO",
            "AC",
            "ACT",
            "ACTI",
            "ACTIO",
            "ACTION",
            "ACTION:",
            "{",
            #"{"action":"caution""#,
            "ACTION: caution\nSEVERITY: high"
        ]
        for prefix in holdbacks {
            XCTAssertNil(
                AdvocateCoachStreamParser.parsePartial(prefix),
                "Expected partial holdback for '\(prefix)'"
            )
        }

        // 1-token NOOP and NOOP + silent CLAIM preservation
        let noopOnly = try XCTUnwrap(AdvocateCoachStreamParser.parsePartial("NOOP"))
        XCTAssertTrue(noopOnly.isNoop)
        XCTAssertFalse(noopOnly.hasRenderableContent)
        XCTAssertEqual(noopOnly.action, .noop)
        XCTAssertNil(noopOnly.claimToRecord)

        let noopWithClaimRaw = """
        <think>routine price mention, no flag</think>
        NOOP
        CLAIM: Quoted $200 consultation fee
        """
        let noopPartial = try XCTUnwrap(AdvocateCoachStreamParser.parsePartial(noopWithClaimRaw))
        XCTAssertTrue(noopPartial.isNoop)
        XCTAssertFalse(noopPartial.hasRenderableContent)
        XCTAssertEqual(noopPartial.claimToRecord, "Quoted $200 consultation fee")

        let noopFinal = try XCTUnwrap(AdvocateCoachStreamParser.finalize(noopWithClaimRaw))
        XCTAssertEqual(noopFinal.action, .noop)
        XCTAssertEqual(noopFinal.visualMark, .none)
        XCTAssertEqual(noopFinal.claimToRecord, "Quoted $200 consultation fee")

        // ACTION: noop also preserves CLAIM
        let actionNoopFinal = try XCTUnwrap(
            AdvocateCoachStreamParser.finalize("ACTION: noop\nCLAIM: Follow-up scheduled in two weeks")
        )
        XCTAssertEqual(actionNoopFinal.action, .noop)
        XCTAssertEqual(actionNoopFinal.claimToRecord, "Follow-up scheduled in two weeks")

        // Progressive streaming: SUMMARY renders immediately, then BADGE, WHY, ASK stream in live
        let step1 = try XCTUnwrap(
            AdvocateCoachStreamParser.parsePartial(
                """
                ACTION: caution
                SEVERITY: high
                SUMMARY: Blood leech therapy before diagnosis
                """
            )
        )
        XCTAssertFalse(step1.isNoop)
        XCTAssertTrue(step1.isPartial)
        XCTAssertTrue(step1.hasRenderableContent)
        XCTAssertEqual(step1.action, .caution)
        XCTAssertEqual(step1.severity, .high)
        XCTAssertEqual(step1.visualMark, .warningBox)
        XCTAssertEqual(step1.claimSummary, "Blood leech therapy before diagnosis")
        XCTAssertNil(step1.reasoning)
        XCTAssertNil(step1.askPrompt)

        let step2Raw = """
        <think>high risk clinical recommendation</think>
        ACTION: caution
        SEVERITY: high
        SUMMARY: Blood leech therapy before diagnosis
        BADGE: No diagnosis yet
        WHY: Blood leech therapy carries infection and bleeding risks and is only used in narrow venous-congestion cases.
        ASK: Pause & ask: Why recommend this before diagnosing what we're treating?
        CLAIM: Recommended blood leech therapy prior to exam
        """
        let step2 = try XCTUnwrap(AdvocateCoachStreamParser.parsePartial(step2Raw))
        XCTAssertEqual(step2.verdictBadge, "No diagnosis yet")
        XCTAssertEqual(
            step2.reasoning,
            "Blood leech therapy carries infection and bleeding risks and is only used in narrow venous-congestion cases."
        )
        XCTAssertEqual(step2.askPrompt, "Pause & ask: Why recommend this before diagnosing what we're treating?")
        XCTAssertEqual(step2.claimToRecord, "Recommended blood leech therapy prior to exam")

        let finalized = try XCTUnwrap(AdvocateCoachStreamParser.finalize(step2Raw))
        XCTAssertEqual(finalized.action, .caution)
        XCTAssertEqual(finalized.severity, .high)
        XCTAssertEqual(finalized.claimSummary, "Blood leech therapy before diagnosis")
        XCTAssertEqual(finalized.verdictBadge, "No diagnosis yet")
        XCTAssertEqual(finalized.reasoning, step2.reasoning)
        XCTAssertEqual(finalized.askPrompt, step2.askPrompt)
        XCTAssertEqual(finalized.claimToRecord, "Recommended blood leech therapy prior to exam")
        XCTAssertEqual(finalized.visualMark, .warningBox)

        // Alias keys & placeholder suppression (none / null / - / n/a)
        let aliasRaw = """
        ACTION: verify
        TITLE: Unsourced 95% claim
        VERDICT: Verify source
        REASONING: No study or sample size was cited for this recovery claim.
        SAY: none
        RECORD: -
        MARK: underline
        """
        let aliasFinal = try XCTUnwrap(AdvocateCoachStreamParser.finalize(aliasRaw))
        XCTAssertEqual(aliasFinal.action, .verify)
        XCTAssertEqual(aliasFinal.severity, .low)
        XCTAssertEqual(aliasFinal.claimSummary, "Unsourced 95% claim")
        XCTAssertEqual(aliasFinal.verdictBadge, "Verify source")
        XCTAssertEqual(aliasFinal.reasoning, "No study or sample size was cited for this recovery claim.")
        XCTAssertNil(aliasFinal.askPrompt)
        XCTAssertNil(aliasFinal.claimToRecord)
        XCTAssertEqual(aliasFinal.visualMark, .underline)

        // JSON fallback inside AdvocateCoachStreamParser.finalize
        let jsonFallback = try XCTUnwrap(
            AdvocateCoachStreamParser.finalize(
                #"{"action":"contradiction","severity":"high","claim_summary":"Quote jumped $4k","verdict_badge":"Price conflict","reasoning":"Earlier total was $8k, now $12k."}"#
            )
        )
        XCTAssertEqual(jsonFallback.action, .contradiction)
        XCTAssertEqual(jsonFallback.severity, .high)
        XCTAssertEqual(jsonFallback.claimSummary, "Quote jumped $4k")
        XCTAssertEqual(jsonFallback.reasoning, "Earlier total was $8k, now $12k.")
    }

    func testResponseParserSupportsBothLegacyJSONAndStreamingKeyedCoachFormatEnglishAndBengali() throws {
        // Keyed English via AdvocateResponseParser.parse
        let enKeyed = """
        ACTION: caution
        SEVERITY: high
        SUMMARY: Prescribed oxycodone without exam
        BADGE: Clinical red flag
        WHY: Oxycodone carries dependence and overdose risk and should not be prescribed without history and diagnosis.
        ASK: Pause & ask: Why prescribe an opioid before examining me?
        CLAIM: Suggested oxycodone without exam
        """
        let enParsed = try XCTUnwrap(AdvocateResponseParser.parse(enKeyed))
        XCTAssertEqual(enParsed.action, .caution)
        XCTAssertEqual(enParsed.severity, .high)
        XCTAssertEqual(enParsed.visualMark, .warningBox)
        XCTAssertEqual(enParsed.claimSummary, "Prescribed oxycodone without exam")
        XCTAssertEqual(enParsed.verdictBadge, "Clinical red flag")
        XCTAssertEqual(
            enParsed.reasoning,
            "Oxycodone carries dependence and overdose risk and should not be prescribed without history and diagnosis."
        )
        XCTAssertEqual(enParsed.askPrompt, "Pause & ask: Why prescribe an opioid before examining me?")
        XCTAssertEqual(enParsed.claimToRecord, "Suggested oxycodone without exam")

        // Keyed Bengali via AdvocateResponseParser.parse
        let bnKeyed = """
        ACTION: caution
        SEVERITY: high
        SUMMARY: পরীক্ষা ছাড়া রক্ত জোঁক থেরাপি
        BADGE: পরীক্ষা হয়নি
        WHY: কোনো পরীক্ষা বা রোগ নির্ণয় ছাড়া জোঁক থেরাপিতে সংক্রমণ ও রক্তপাতের ঝুঁকি থাকে।
        ASK: একটু থেমে জিজ্ঞাসা করুন: কোনো পরীক্ষা ছাড়া এই চিকিৎসা কেন বলছেন?
        CLAIM: পরীক্ষা ছাড়া জোঁক থেরাপির পরামর্শ
        """
        let bnParsed = try XCTUnwrap(AdvocateResponseParser.parse(bnKeyed))
        XCTAssertEqual(bnParsed.action, .caution)
        XCTAssertEqual(bnParsed.severity, .high)
        XCTAssertEqual(bnParsed.claimSummary, "পরীক্ষা ছাড়া রক্ত জোঁক থেরাপি")
        XCTAssertEqual(bnParsed.verdictBadge, "পরীক্ষা হয়নি")
        XCTAssertEqual(bnParsed.reasoning, "কোনো পরীক্ষা বা রোগ নির্ণয় ছাড়া জোঁক থেরাপিতে সংক্রমণ ও রক্তপাতের ঝুঁকি থাকে।")
        XCTAssertEqual(bnParsed.askPrompt, "একটু থেমে জিজ্ঞাসা করুন: কোনো পরীক্ষা ছাড়া এই চিকিৎসা কেন বলছেন?")
        XCTAssertEqual(bnParsed.claimToRecord, "পরীক্ষা ছাড়া জোঁক থেরাপির পরামর্শ")

        // Legacy JSON still works identically
        let legacyJSON = #"{"action":"support","severity":"low","claim_summary":"Checked allergies first","verdict_badge":"Good step"}"#
        let legacyParsed = try XCTUnwrap(AdvocateResponseParser.parse(legacyJSON))
        XCTAssertEqual(legacyParsed.action, .support)
        XCTAssertEqual(legacyParsed.visualMark, .checkmark)
    }

    func testPromptBuildersOurSideAlliesLoyaltyCustomSpeakerLabelsAndLeanWindow() {
        var state = AdvocateSessionState(
            brief: AdvocateBrief(counterparty: "Insurance adjuster", goal: "Protect our claim", mode: .hybrid)
        )
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        // Populate 12 rolling turns and 24 claims in state; verify prompt slices to lean 8 / 16 limits!
        for i in 1...12 {
            state.appendTurn(
                AdvocateTranscriptTurn(
                    timestamp: baseDate.addingTimeInterval(Double(i)),
                    speakerLabel: i % 2 == 0 ? "Our Side · Wife" : "Counterparty",
                    text: "Conversation turn #\(i) with enough detail",
                    speakerRole: i % 2 == 0 ? .user : .counterparty
                )
            )
        }
        for i in 1...24 {
            _ = state.apply(
                AdvocateEvaluation(
                    action: .noop,
                    severity: .low,
                    claimSummary: "",
                    verdictBadge: "",
                    claimToRecord: "Ledger fact #\(i)"
                ),
                now: baseDate.addingTimeInterval(Double(i))
            )
        }
        XCTAssertEqual(state.rollingTurns.count, 12)
        XCTAssertEqual(state.claimsLedger.count, 24)

        let coachMessages = AdvocatePromptBuilder.buildMessages(
            state: state,
            latestUtterance: "You have to sign the release today or lose coverage.",
            latestSpeaker: .counterparty,
            latestSpeakerLabel: "Counterparty 2"
        )
        XCTAssertTrue(coachMessages[0].content.contains("EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty]"))
        XCTAssertTrue(coachMessages[0].content.contains("NEVER critique, push back on, or suggest questions against [You] or [Our Side · ...]"))
        XCTAssertTrue(coachMessages[1].content.contains("LATEST UTTERANCE [Counterparty 2]:"))
        // Lean window checks: turn #4 dropped, turn #5..#12 kept; fact #8 dropped, fact #9..#24 kept
        XCTAssertFalse(coachMessages[1].content.contains("Conversation turn #4 "))
        XCTAssertTrue(coachMessages[1].content.contains("Conversation turn #5 "))
        XCTAssertTrue(coachMessages[1].content.contains("Conversation turn #12 "))
        XCTAssertFalse(coachMessages[1].content.contains("Ledger fact #8\n"))
        XCTAssertTrue(coachMessages[1].content.contains("Ledger fact #9"))
        XCTAssertTrue(coachMessages[1].content.contains("Ledger fact #24"))

        let cueMessages = AdvocatePromptBuilder.buildAnswerCueMessages(
            state: state,
            latestUtterance: "We already sent the photos yesterday.",
            latestSpeaker: .user,
            latestSpeakerLabel: "Our Side · Wife"
        )
        XCTAssertTrue(cueMessages[0].content.contains("EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty]"))
        XCTAssertTrue(cueMessages[1].content.contains("LATEST UTTERANCE [Our Side · Wife]:"))
        XCTAssertFalse(cueMessages[1].content.contains("Conversation turn #4 "))
        XCTAssertTrue(cueMessages[1].content.contains("Conversation turn #5 "))
    }
}
