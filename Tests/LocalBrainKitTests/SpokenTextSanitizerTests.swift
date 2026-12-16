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

    func testPrepareForBengaliVITSReplacesUnsupportedDigitsAndPunctuation() {
        // Empty and non-speakable noise stay empty
        XCTAssertEqual(SpokenTextSanitizer.prepareForBengaliVITS(""), "")
        XCTAssertEqual(SpokenTextSanitizer.prepareForBengaliVITS("   ---   "), "")
        XCTAssertEqual(SpokenTextSanitizer.prepareForBengaliVITS("।"), "")

        // Bengali digits ৭ and ৯ are spoken out; ০-৬ and ৮ are preserved
        XCTAssertEqual(
            SpokenTextSanitizer.prepareForBengaliVITS("সময় ৭:৪৯।"),
            "সময় সাত, ৪ নয়।"
        )
        XCTAssertEqual(
            SpokenTextSanitizer.prepareForBengaliVITS("সংখ্যা ০১২৩৪৫৬৮।"),
            "সংখ্যা ০১২৩৪৫৬৮।"
        )

        // ASCII digits 0-9 convert when Bengali script is present
        XCTAssertEqual(
            SpokenTextSanitizer.prepareForBengaliVITS("দাম 0123456789 টাকা।"),
            "দাম ০১২৩৪৫৬ সাত ৮ নয় টাকা।"
        )

        // Punctuation missing from VITS vocab: :, ;, (, ), /, %, ASCII '
        XCTAssertEqual(
            SpokenTextSanitizer.prepareForBengaliVITS("এটা: ভালো; (সকাল/বিকেল) 50% 'ঠিক' আছে।"),
            "এটা, ভালো, সকাল বিকেল, ৫০ শতাংশ ’ঠিক’ আছে।"
        )

        // ZWNJ preserved in Bengali words
        XCTAssertEqual(
            SpokenTextSanitizer.prepareForBengaliVITS("র\u{200C}্যাব আসছে।"),
            "র\u{200C}্যাব আসছে।"
        )

        // Pure English text keeps ASCII digits intact while normalizing punctuation
        let pureEnglish = SpokenTextSanitizer.prepareForBengaliVITS("Version 7: 90% (ok)")
        XCTAssertTrue(pureEnglish.contains("7"))
        XCTAssertTrue(pureEnglish.contains("90"))
        XCTAssertFalse(pureEnglish.contains(":"))
        XCTAssertFalse(pureEnglish.contains("("))
        XCTAssertFalse(pureEnglish.contains(")"))
        XCTAssertFalse(pureEnglish.contains("%"))
    }

    func testExpandsEmailAddressesDomainsAndSlashesForCleanSpeech() {
        XCTAssertEqual(SpokenTextSanitizer.defaultMaxChunkCharacters, 150)

        XCTAssertEqual(
            SpokenTextSanitizer.sanitize("Draft ready for bob.smith@gmail.com."),
            "Draft ready for bob dot smith at gmail dot com."
        )
        XCTAssertEqual(
            SpokenTextSanitizer.sanitize("Send to jane_doe-42@my-company.co.uk please"),
            "Send to jane doe 42 at my company dot co dot uk please"
        )
        XCTAssertEqual(
            SpokenTextSanitizer.sanitize("Visit example.com or docs.swift.org today."),
            "Visit example dot com or docs dot swift dot org today."
        )
        XCTAssertEqual(
            SpokenTextSanitizer.sanitize("Check GitHub.IO and OpenAI.AI."),
            "Check GitHub dot IO and OpenAI dot AI."
        )
        XCTAssertEqual(
            SpokenTextSanitizer.sanitize("Choose option a/b now."),
            "Choose option a b now."
        )

        // Default chunk limit (150) splits long clauses cleanly under the cap.
        let longClause = Array(repeating: "this is a clear spoken clause,", count: 12).joined(separator: " ")
        let defaultChunks = SpokenTextSanitizer.chunkForSynthesis(longClause)
        XCTAssertGreaterThan(defaultChunks.count, 2)
        for chunk in defaultChunks {
            XCTAssertLessThanOrEqual(chunk.count, SpokenTextSanitizer.defaultMaxChunkCharacters + 1)
        }
    }

    func testStripsLeakedControlTagsAndActionToolJSONObjects() {
        let pureTagsAndJSON = [
            "[POINT:500,300:Save]",
            "[POINT:none]",
            "[SHAPE:circle:500,400;560,400:save]",
            "[HIGHLIGHT:100,400,600,430:error message]",
            "[e1]",
            "[e12]",
            "[e999]",
            #"{"action":"click_ref","ref":"e1"}"#,
            #"{"actions":[{"action":"open_url","url":"https://mail.google.com"},{"action":"click_ref","ref":"e1"}]}"#,
            #"{"name":"type_ref","arguments":{"ref":"e2","text":"hello {world} \"test\""}}"#
        ]
        for sample in pureTagsAndJSON {
            XCTAssertEqual(SpokenTextSanitizer.sanitize(sample), "", "Expected empty for \(sample)")
            XCTAssertTrue(SpokenTextSanitizer.chunkForSynthesis(sample).isEmpty, "Expected no chunks for \(sample)")
        }

        let mixedPoint = SpokenTextSanitizer.sanitize("Click the Save button [POINT:500,300:Save]")
        XCTAssertEqual(mixedPoint, "Click the Save button")

        let mixedShapeAndHighlight = SpokenTextSanitizer.sanitize(
            "[SHAPE:circle:500,400;560,400:save] That is the save button. [HIGHLIGHT:100,400,600,430:form]"
        )
        XCTAssertEqual(mixedShapeAndHighlight, "That is the save button.")

        let mixedElementRef = SpokenTextSanitizer.sanitize("Opening Compose [e12] now.")
        XCTAssertEqual(mixedElementRef, "Opening Compose now.")

        let mixedJSON = SpokenTextSanitizer.sanitize(
            #"Clicking Compose now. {"action":"click_ref","ref":"e1"}"#
        )
        XCTAssertEqual(mixedJSON, "Clicking Compose now.")

        let mixedNestedToolJSON = SpokenTextSanitizer.sanitize(
            #"{"name":"open_url","arguments":{"url":"https://example.com"}} Opening Example dot com."#
        )
        XCTAssertEqual(mixedNestedToolJSON, "Opening Example dot com.")

        // Bengali prose mixed with leaked control tag or JSON remains intact
        let mixedBengali = SpokenTextSanitizer.sanitize(
            #"আমি এখন সেভ করছি। [POINT:500,300:Save] {"action":"click_ref","ref":"e1"}"#
        )
        XCTAssertEqual(mixedBengali, "আমি এখন সেভ করছি।")
    }
}
