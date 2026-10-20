import XCTest
@testable import LocalBrainKit

final class WebPageReadingTests: XCTestCase {
    func testChromiumFamilyIsRecognisedByBundlePrefix() {
        for id in ["com.google.Chrome", "com.google.Chrome.canary", "org.chromium.Chromium",
                   "com.brave.Browser", "com.brave.Browser.beta", "com.microsoft.edgemac"] {
            XCTAssertTrue(WebPageReading.isChromiumBrowser(bundleIdentifier: id), id)
        }
        for id in ["com.apple.Safari", "org.mozilla.firefox", "com.google.Keystone", ""] {
            XCTAssertFalse(WebPageReading.isChromiumBrowser(bundleIdentifier: id), id)
        }
        XCTAssertFalse(WebPageReading.isChromiumBrowser(bundleIdentifier: nil))
    }

    func testOnlyHttpAndHttpsAreWebURLs() {
        XCTAssertTrue(WebPageReading.isWebURL("https://www.youtube.com/results?search_query=x"))
        XCTAssertTrue(WebPageReading.isWebURL("HTTP://example.com"))
        XCTAssertFalse(WebPageReading.isWebURL("chrome://newtab/"))
        XCTAssertFalse(WebPageReading.isWebURL("about:blank"))
        XCTAssertFalse(WebPageReading.isWebURL(""))
        XCTAssertFalse(WebPageReading.isWebURL(nil))
    }

    func testLabelPrefersTitleThenDescriptionThenChildTexts() {
        XCTAssertEqual(WebPageReading.label(title: " Song ", description: "d", childTexts: ["t"]), "Song")
        XCTAssertEqual(WebPageReading.label(title: "  ", description: "Desc", childTexts: ["t"]), "Desc")
        XCTAssertEqual(WebPageReading.label(title: nil, description: nil, childTexts: ["a", " ", "b"]), "a b")
    }

    func testLabelJoinsAtMostThreeNonBlankChildTexts() {
        XCTAssertEqual(WebPageReading.label(title: nil, description: nil, childTexts: ["a", "b", "", "c", "d"]), "a b c")
    }

    func testLabelIsCutAndEmptyWhenNothingNamesIt() {
        let long = String(repeating: "x", count: 500)
        XCTAssertEqual(WebPageReading.label(title: long, description: nil, childTexts: []).count, 200)
        XCTAssertEqual(WebPageReading.label(title: nil, description: nil, childTexts: []), "")
    }

    func testChildTextsAreNotReadWhenTheElementIsAlreadyNamed() {
        var reads = 0
        _ = WebPageReading.label(title: "Named", description: nil, childTexts: { reads += 1; return ["x"] }())
        XCTAssertEqual(reads, 0)
    }
}
