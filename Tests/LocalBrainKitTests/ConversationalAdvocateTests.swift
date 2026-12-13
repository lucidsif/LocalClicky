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

        // 2 seconds later: low-severity support is suppressed, but its claim is still recorded!
        let suppressed = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Standard intake question",
            verdictBadge: "Looks reasonable",
            visualMark: .checkmark,
            claimToRecord: "Asked about prior allergies"
        )
        XCTAssertNil(state.apply(suppressed, now: t0.addingTimeInterval(2.0)))
        XCTAssertEqual(state.activeCallouts.count, 1)
        XCTAssertTrue(state.claimsLedger.contains("Asked about prior allergies"))

        // 3 seconds later: high-severity caution bypasses cooldown
        let highCaution = AdvocateEvaluation(
            action: .caution,
            severity: .high,
            claimSummary: "Suggests blood leech therapy without diagnosis",
            verdictBadge: "No diagnosis yet",
            askPrompt: "Pause & ask: Why recommend this before diagnosing what we're treating?",
            visualMark: .warningBox,
            claimToRecord: "Recommended blood leech therapy before diagnosis"
        )
        let highCallout = state.apply(highCaution, now: t0.addingTimeInterval(3.0))
        XCTAssertNotNil(highCallout)
        XCTAssertTrue(highCallout?.pinned == true)
        XCTAssertNil(highCallout?.expiresAt)

        // 4 seconds later (1s after highCaution): contradiction also bypasses cooldown even at medium severity
        let contradiction = AdvocateEvaluation(
            action: .contradiction,
            severity: .medium,
            claimSummary: "Now says no side effects after earlier mentioning bleeding risk",
            verdictBadge: "Contradiction",
            askPrompt: "Pause & ask: Earlier you mentioned bleeding risk—which is accurate?",
            visualMark: .warningBox
        )
        let contradictionCallout = state.apply(contradiction, now: t0.addingTimeInterval(4.0))
        XCTAssertNotNil(contradictionCallout)
        XCTAssertTrue(contradictionCallout?.pinned == true)
        XCTAssertEqual(state.activeCallouts.count, 3)

        // At t0 + 9.5s (> 5s after t0+4s): normal callout is allowed again
        let resumed = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Acknowledged need for lab work first",
            verdictBadge: "Good step",
            visualMark: .checkmark
        )
        XCTAssertNotNil(state.apply(resumed, now: t0.addingTimeInterval(9.5)))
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
        XCTAssertEqual(card1.expiresAt, t0.addingTimeInterval(18))

        let ephemeral2 = AdvocateEvaluation(
            action: .verify,
            severity: .low,
            claimSummary: "Mentioned weekly follow-up",
            verdictBadge: "Clarify schedule",
            visualMark: .questionCallout
        )
        let card2 = try XCTUnwrap(state.apply(ephemeral2, now: t0.addingTimeInterval(12)))
        XCTAssertEqual(state.activeCallouts.count, 3)

        // Adding a 4th card at t0+17s (before card1 expires at t0+18s) should evict ephemeral card1,
        // NOT the older pinnedHigh card!
        let ephemeral3 = AdvocateEvaluation(
            action: .support,
            severity: .low,
            claimSummary: "Explained rare-case indication",
            verdictBadge: "Rare edge case",
            visualMark: .checkmark
        )
        let card3 = try XCTUnwrap(state.apply(ephemeral3, now: t0.addingTimeInterval(17)))
        XCTAssertEqual(state.activeCallouts.count, 3)
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == pinnedCard.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card3.id }))
        XCTAssertTrue(state.activeCallouts.contains(where: { $0.id == card2.id }))
        XCTAssertFalse(state.activeCallouts.contains(where: { $0.id == card1.id }))

        // After ephemeral lifetime passes (t0+35s), ephemeral cards expire while pinnedHigh remains.
        state.pruneExpiredCallouts(now: t0.addingTimeInterval(35))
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
}
