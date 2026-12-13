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

        let bengaliLimit = SpokenTextSanitizer.maxPlausibleAudioDurationSeconds(for: "আমি ভালো আছি।")
        XCTAssertGreaterThanOrEqual(bengaliLimit, 5.0)
        let equalLengthEnglish = String(repeating: "a", count: "আমি ভালো আছি।".count)
        XCTAssertGreaterThan(
            bengaliLimit,
            SpokenTextSanitizer.maxPlausibleAudioDurationSeconds(for: equalLengthEnglish)
        )
    }

    func testSanitizesBengaliProsePreservesScriptConjunctsAndStripsNoise() {
        let raw = """
        <think>আভ্যন্তরীণ চিন্তা যা বলা যাবে না</think>
        ## **স্বাগতম!** 🚀
        - আমি র\u{200D}্যাব ও র\u{200C}্যাবের খবর বলছি — বিস্তারিত [এখানে](https://example.com) দেখুন।।
        ```python
        print("skip")
        ```
        """
        let cleaned = SpokenTextSanitizer.sanitize(raw)
        XCTAssertFalse(cleaned.contains("আভ্যন্তরীণ"))
        XCTAssertFalse(cleaned.contains("🚀"))
        XCTAssertFalse(cleaned.contains("https://"))
        XCTAssertFalse(cleaned.contains("print"))
        XCTAssertFalse(cleaned.contains("**"))
        XCTAssertTrue(cleaned.contains("স্বাগতম!"))
        XCTAssertTrue(cleaned.contains("র\u{200D}্যাব"))
        XCTAssertTrue(cleaned.contains("র\u{200C}্যাবের"))
        XCTAssertTrue(cleaned.contains("এখানে দেখুন।"))
        XCTAssertFalse(cleaned.contains("।।"))
    }

    func testPreservesShortValidBengaliRepliesAndDropsBengaliNoise() {
        XCTAssertEqual(SpokenTextSanitizer.sanitize("হ্যাঁ।"), "হ্যাঁ।")
        XCTAssertEqual(SpokenTextSanitizer.sanitize("না।"), "না।")
        XCTAssertEqual(SpokenTextSanitizer.sanitize("না"), "না")
        XCTAssertEqual(SpokenTextSanitizer.sanitize("ঠিক আছে।"), "ঠিক আছে।")

        XCTAssertEqual(SpokenTextSanitizer.chunkForSynthesis("হ্যাঁ।"), ["হ্যাঁ।"])
        XCTAssertEqual(SpokenTextSanitizer.chunkForSynthesis("না।"), ["না।"])
        XCTAssertEqual(SpokenTextSanitizer.chunkForSynthesis("না"), ["না।"])
        XCTAssertEqual(SpokenTextSanitizer.chunkForSynthesis("ঠিক আছে"), ["ঠিক আছে।"])

        for noise in ["।", "॥", "১।", "🚀✨"] {
            XCTAssertEqual(SpokenTextSanitizer.sanitize(noise), "", "Expected empty for \(noise)")
            XCTAssertTrue(SpokenTextSanitizer.chunkForSynthesis(noise).isEmpty, "Expected no chunks for \(noise)")
        }
    }

    func testChunksBengaliSentencesOnDariWithAndWithoutSpace() {
        let withSpace = "আমি ভালো আছি। আপনি কেমন আছেন?"
        XCTAssertEqual(
            SpokenTextSanitizer.chunkForSynthesis(withSpace),
            ["আমি ভালো আছি।", "আপনি কেমন আছেন?"]
        )

        let withoutSpace = "আমি ভালো আছি।আপনি কেমন আছেন?"
        XCTAssertEqual(
            SpokenTextSanitizer.chunkForSynthesis(withoutSpace),
            ["আমি ভালো আছি।", "আপনি কেমন আছেন?"]
        )

        let doubleDari = "প্রথম বাক্য॥ দ্বিতীয় বাক্য"
        XCTAssertEqual(
            SpokenTextSanitizer.chunkForSynthesis(doubleDari),
            ["প্রথম বাক্য।", "দ্বিতীয় বাক্য।"]
        )
    }
}
