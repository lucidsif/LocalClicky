import XCTest
@testable import LocalBrainKit

final class SpokenTextSanitizerTests: XCTestCase {
    func testStripsThinkBlocksMarkdownURLsAndEmojis() {
        let raw = """
        <think>internal chain of thought that must never be spoken</think>
        ## **Quick Answer** 🚀
        - Check `max_tokens` -> see [the docs](https://example.com/docs) — it's **safe** & fast…
        ```swift
        let x = 42
        ```
        """
        let cleaned = SpokenTextSanitizer.sanitize(raw)
        XCTAssertFalse(cleaned.contains("internal chain"))
        XCTAssertFalse(cleaned.contains("https://"))
        XCTAssertFalse(cleaned.contains("let x = 42"))
        XCTAssertFalse(cleaned.contains("**"))
        XCTAssertFalse(cleaned.contains("🚀"))
        XCTAssertTrue(cleaned.contains("Quick Answer"))
        XCTAssertTrue(cleaned.contains("max tokens to see the docs"))
        XCTAssertTrue(cleaned.contains("safe and fast."))
    }

    func testDropsPunctuationOnlyAndSingleListNumberFragments() {
        for noise in ["", "   ", "---", "```", "***", "...", "1.", "•", "→", "🚀✨", "()"] {
            XCTAssertEqual(SpokenTextSanitizer.sanitize(noise), "", "Expected empty for \(noise)")
            XCTAssertTrue(SpokenTextSanitizer.chunkForSynthesis(noise).isEmpty, "Expected no chunks for \(noise)")
        }
    }

    func testChunksLongRunOnTextUnderLimitWithTerminalPunctuation() {
        let longText = Array(repeating: "this is a clear spoken clause,", count: 14).joined(separator: " ")
        let chunks = SpokenTextSanitizer.chunkForSynthesis(longText, maxCharacters: 140)
        XCTAssertGreaterThan(chunks.count, 2)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, 141)
            XCTAssertTrue(chunk.hasSuffix(".") || chunk.hasSuffix("!") || chunk.hasSuffix("?"))
        }
    }

    func testRunawayDurationBoundAllowsNormalSpeechAndRejectsBabble() {
        let shortLimit = SpokenTextSanitizer.maxPlausibleAudioDurationSeconds(for: "check the settings.")
        XCTAssertGreaterThanOrEqual(shortLimit, 5.0)
        XCTAssertLessThan(shortLimit, 12.0)
    }
}
