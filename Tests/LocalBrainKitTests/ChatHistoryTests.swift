import Foundation
import XCTest
@testable import LocalBrainKit

final class ChatHistoryTests: XCTestCase {
    func testStreamingTurnLifecycleSanitizesTagsPreservesBengaliAndRecordsMetadata() {
        var store = ChatHistoryStore()
        XCTAssertTrue(store.isEmpty)
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.latestEntry)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let id = store.beginStreamingTurn(
            userText: "  সেটিংস কোথায়?  ",
            routeLabel: "Screen",
            backendShortName: "Studio",
            modelName: "qwen3-vl",
            isLiveCompanion: true,
            timestamp: t0
        )

        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.latestEntry?.id, id)
        XCTAssertEqual(store.latestEntry?.userText, "সেটিংস কোথায়?")
        XCTAssertEqual(store.latestEntry?.assistantText, "")
        XCTAssertEqual(store.latestEntry?.isStreaming, true)
        XCTAssertEqual(store.latestEntry?.isLiveCompanion, true)

        // Streaming turns must not leak into promptExchanges() until finished.
        XCTAssertTrue(store.promptExchanges().isEmpty)

        // Incremental streaming update strips <think>, [POINT:...], [SHAPE:...], [HIGHLIGHT:...],
        // [MOTION:...], [STEP:...], unclosed trailing tags, and excess blank lines while preserving Bengali.
        store.updateStreamingReply(
            id: id,
            partialRawText: """
            <think>checking top right corner</think>
            উপরে ডানদিকে [POINT:920,44:Settings] সেটিংস আইকন আছে। [SHAPE:circle:920,44;940,44:gear]


            
            এখানে ক্লিক করুন। [HIGHLIGHT:900,30,940,60:icon] [MOTION:pulse] [STEP:1:click] [POINT:120,
            """,
            routeLabel: "Pointing"
        )

        XCTAssertEqual(store.latestEntry?.routeLabel, "Pointing")
        XCTAssertEqual(store.latestEntry?.isStreaming, true)
        XCTAssertEqual(
            store.latestEntry?.assistantText,
            "উপরে ডানদিকে সেটিংস আইকন আছে।\n\nএখানে ক্লিক করুন।"
        )

        store.finishStreamingTurn(
            id: id,
            finalText: "<think>done</think>উপরে ডানদিকে সেটিংস আইকন আছে। [POINT:920,44:Settings]",
            routeLabel: "Pointing",
            backendShortName: "T3 Maple",
            modelName: "kimi-k3",
            latencyMs: 342
        )

        guard let finished = store.latestEntry else {
            return XCTFail("Expected finished entry")
        }
        XCTAssertEqual(finished.isStreaming, false)
        XCTAssertEqual(finished.assistantText, "উপরে ডানদিকে সেটিংস আইকন আছে।")
        XCTAssertEqual(finished.routeLabel, "Pointing")
        XCTAssertEqual(finished.backendShortName, "T3 Maple")
        XCTAssertEqual(finished.modelName, "kimi-k3")
        XCTAssertEqual(finished.latencyMs, 342)

        let exchanges = store.promptExchanges()
        XCTAssertEqual(exchanges.count, 1)
        XCTAssertEqual(exchanges[0].userTranscript, "সেটিংস কোথায়?")
        XCTAssertEqual(exchanges[0].assistantResponse, "উপরে ডানদিকে সেটিংস আইকন আছে।")
    }

    func testFinishStreamingTurnFallsBackToPartialOrDropsEmptyOrphan() {
        var store = ChatHistoryStore()

        // 1. Orphan with no streamed text and empty final text is dropped cleanly.
        let orphanId = store.beginStreamingTurn(userText: "hello?")
        store.finishStreamingTurn(id: orphanId, finalText: "<think>only thoughts</think>   ")
        XCTAssertTrue(store.isEmpty)

        // 2. If partial text exists and finalText sanitizes to empty, keep partial text.
        let fallbackId = store.beginStreamingTurn(userText: "what is 2 + 2?")
        store.updateStreamingReply(id: fallbackId, partialRawText: "It is 4.")
        store.finishStreamingTurn(id: fallbackId, finalText: "   [POINT:10,20:none]  ", latencyMs: 120)

        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.latestEntry?.assistantText, "It is 4.")
        XCTAssertEqual(store.latestEntry?.isStreaming, false)
        XCTAssertEqual(store.latestEntry?.latencyMs, 120)
    }

    func testCancelStreamingTurnDropsEmptyAndPreservesNonEmptyPartial() {
        var store = ChatHistoryStore()

        let emptyId = store.beginStreamingTurn(userText: "cancelled early")
        store.cancelStreamingTurn(id: emptyId)
        XCTAssertTrue(store.isEmpty)

        let partialId = store.beginStreamingTurn(userText: "tell me a story")
        store.updateStreamingReply(id: partialId, partialRawText: "Once upon a time...")
        store.cancelStreamingTurn(id: partialId)

        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.latestEntry?.isStreaming, false)
        XCTAssertEqual(store.latestEntry?.assistantText, "Once upon a time...")
        XCTAssertEqual(store.promptExchanges().count, 1)
    }

    func testDisplayCap50AndPromptContextCap10ExcludingStreamingTurns() {
        var store = ChatHistoryStore()
        for i in 1...60 {
            store.appendCompletedTurn(
                userText: "question \(i)",
                assistantText: "answer \(i)",
                routeLabel: "Chat",
                backendShortName: "Studio",
                latencyMs: i * 10
            )
        }

        XCTAssertEqual(store.count, ChatHistoryStore.maxDisplayEntries)
        XCTAssertEqual(store.count, 50)
        XCTAssertEqual(store.entries.first?.userText, "question 11")
        XCTAssertEqual(store.entries.last?.userText, "question 60")

        // Start a 51st streaming turn: drops question 11 from display, and must NOT enter promptExchanges().
        _ = store.beginStreamingTurn(userText: "live question 61")
        XCTAssertEqual(store.count, 50)
        XCTAssertEqual(store.entries.first?.userText, "question 12")
        XCTAssertEqual(store.latestEntry?.userText, "live question 61")
        XCTAssertEqual(store.latestEntry?.isStreaming, true)

        let exchanges = store.promptExchanges()
        XCTAssertEqual(exchanges.count, ChatHistoryStore.maxPromptContextExchanges)
        XCTAssertEqual(exchanges.count, 10)
        XCTAssertEqual(exchanges.first?.userTranscript, "question 51")
        XCTAssertEqual(exchanges.last?.userTranscript, "question 60")
        XCTAssertEqual(exchanges.last?.assistantResponse, "answer 60")

        // Init with > 50 entries also caps at maxDisplayEntries.
        let oversized = (1...55).map { ChatHistoryEntry(userText: "u\($0)", assistantText: "a\($0)") }
        let bounded = ChatHistoryStore(entries: oversized)
        XCTAssertEqual(bounded.count, 50)
        XCTAssertEqual(bounded.entries.first?.userText, "u6")
        XCTAssertEqual(bounded.entries.last?.userText, "u55")
    }

    func testFormattedTranscriptForClipboardAndClear() {
        var store = ChatHistoryStore()
        XCTAssertEqual(store.formattedTranscriptForClipboard(), "")

        store.appendCompletedTurn(
            userText: "What's on screen?",
            assistantText: "You have Xcode open. [POINT:400,200:Xcode]",
            routeLabel: "Screen"
        )
        store.appendCompletedTurn(
            userText: "বাংলায় বলো",
            assistantText: "এক্সকোড খোলা আছে।",
            routeLabel: "Chat"
        )

        let expected = """
        You: What's on screen?
        LocalClicky (Screen): You have Xcode open.

        You: বাংলায় বলো
        LocalClicky (Chat): এক্সকোড খোলা আছে।
        """
        XCTAssertEqual(store.formattedTranscriptForClipboard(), expected)

        store.clear()
        XCTAssertTrue(store.isEmpty)
        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(store.formattedTranscriptForClipboard(), "")
        XCTAssertTrue(store.promptExchanges().isEmpty)
    }

    func testChatHistoryEntryCodableRoundTrip() throws {
        let original = ChatHistoryEntry(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 1_700_000_123),
            userText: "hello",
            assistantText: "hi there",
            routeLabel: "Web",
            backendShortName: "T3 Pi",
            modelName: "claude-sonnet-4",
            latencyMs: 215,
            isStreaming: false,
            isLiveCompanion: true
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ChatHistoryEntry.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.inputSource, .liveCompanion)
    }

    func testChatInputSourceDefaultsExplicitValuesAndLegacyJSONDecoding() throws {
        // Explicit & default inputSource on ChatHistoryEntry.
        let defaultVoice = ChatHistoryEntry(userText: "spoken question")
        XCTAssertEqual(defaultVoice.inputSource, .voice)

        let defaultLive = ChatHistoryEntry(userText: "live question", isLiveCompanion: true)
        XCTAssertEqual(defaultLive.inputSource, .liveCompanion)

        let explicitText = ChatHistoryEntry(
            userText: "typed question",
            assistantText: "typed answer",
            inputSource: .text
        )
        XCTAssertEqual(explicitText.inputSource, .text)
        let encodedText = try JSONEncoder().encode(explicitText)
        let decodedText = try JSONDecoder().decode(ChatHistoryEntry.self, from: encodedText)
        XCTAssertEqual(decodedText, explicitText)
        XCTAssertEqual(decodedText.inputSource, .text)

        // Backward-compatible decoding of legacy JSON payloads missing `inputSource`.
        func decodeWithoutInputSource(_ entry: ChatHistoryEntry) throws -> ChatHistoryEntry {
            let encoded = try JSONEncoder().encode(entry)
            guard var json = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                XCTFail("Expected JSON dictionary")
                return entry
            }
            json.removeValue(forKey: "inputSource")
            let legacyData = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(ChatHistoryEntry.self, from: legacyData)
        }

        let legacyVoice = try decodeWithoutInputSource(
            ChatHistoryEntry(userText: "legacy voice", assistantText: "ok", isLiveCompanion: false)
        )
        XCTAssertEqual(legacyVoice.inputSource, .voice)

        let legacyLive = try decodeWithoutInputSource(
            ChatHistoryEntry(userText: "legacy live", assistantText: "ok", isLiveCompanion: true)
        )
        XCTAssertEqual(legacyLive.inputSource, .liveCompanion)
    }

    func testNormalizeTypedInput() {
        XCTAssertNil(ChatHistoryStore.normalizeTypedInput(""))
        XCTAssertNil(ChatHistoryStore.normalizeTypedInput("   \t \n \r\n  "))

        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("  hello world  "),
            "hello world"
        )
        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("  আজকের আবহাওয়া কেমন?  \r\n"),
            "আজকের আবহাওয়া কেমন?"
        )
        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("line 1\r\nline 2\rline 3"),
            "line 1\nline 2\nline 3"
        )
        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("para 1\r\n\r\n\r\n\r\npara 2"),
            "para 1\n\npara 2"
        )
        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("para 1\n\npara 2"),
            "para 1\n\npara 2"
        )
        XCTAssertEqual(
            ChatHistoryStore.normalizeTypedInput("first\n  \n\t\n\nsecond"),
            "first\n\nsecond"
        )
    }

    func testMixedVoiceAndTypedInterleavedTurnsInPromptExchanges() {
        var store = ChatHistoryStore()

        store.appendCompletedTurn(
            userText: "What is on screen?",
            assistantText: "Safari is open.",
            routeLabel: "Screen",
            inputSource: .voice
        )
        let typedId = store.beginStreamingTurn(
            userText: "Summarize the second paragraph",
            routeLabel: "Page",
            backendShortName: "T3 Maple",
            inputSource: .text
        )
        XCTAssertEqual(store.latestEntry?.inputSource, .text)
        store.finishStreamingTurn(
            id: typedId,
            finalText: "It explains the rate limits.",
            latencyMs: 180
        )
        store.appendCompletedTurn(
            userText: "বাংলায় বলো",
            assistantText: "এটি রেট লিমিট ব্যাখ্যা করে।",
            routeLabel: "Chat",
            isLiveCompanion: true
        )
        // An in-flight typed turn should NOT appear in promptExchanges() yet.
        _ = store.beginStreamingTurn(
            userText: "Follow up question",
            routeLabel: "Chat",
            inputSource: .text
        )

        XCTAssertEqual(store.entries.map(\.inputSource), [.voice, .text, .liveCompanion, .text])

        let exchanges = store.promptExchanges()
        XCTAssertEqual(exchanges.count, 3)
        XCTAssertEqual(exchanges[0].userTranscript, "What is on screen?")
        XCTAssertEqual(exchanges[0].assistantResponse, "Safari is open.")
        XCTAssertEqual(exchanges[1].userTranscript, "Summarize the second paragraph")
        XCTAssertEqual(exchanges[1].assistantResponse, "It explains the rate limits.")
        XCTAssertEqual(exchanges[2].userTranscript, "বাংলায় বলো")
        XCTAssertEqual(exchanges[2].assistantResponse, "এটি রেট লিমিট ব্যাখ্যা করে।")
    }
}
