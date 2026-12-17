//
//  WebReachTool.swift
//  LocalBrainKit
//
//  The ONE deliberate exception to LocalClicky's no-cloud rule: an opt-in web
//  tool for questions that genuinely need the internet (current events, "look it
//  up online", "what's the latest…"). It implements the proven core of the
//  agent-reach project natively — web reading + search through Jina Reader
//  (https://r.jina.ai), which returns any page (or a DuckDuckGo results page) as
//  clean markdown with no API key, no cookies, and no system install. See
//  docs/agent-reach-spike.md for why we ship this instead of bundling the full
//  agent-reach toolchain.
//
//  IMPORTANT: this is the only place in LocalBrainKit that contacts a non-local
//  host, and it runs only on the explicit `.webReach` route. All inference and
//  every other feature remain fully local.
//

import Foundation

public enum WebReachTool {
    /// Jina Reader — turns any URL into clean markdown. The single cloud endpoint
    /// this tool uses. Documented + opt-in.
    public static let jinaReaderBase = "https://r.jina.ai/"
    public static var endpointHost: String { "r.jina.ai" }

    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Builds the read URL for a page: `https://r.jina.ai/<original-url>`.
    public static func readURL(for pageURL: String) -> URL? {
        let normalized = pageURL.hasPrefix("http") ? pageURL : "https://\(pageURL)"
        return URL(string: jinaReaderBase + normalized)
    }

    /// Builds a keyless search URL: Jina Reader over a DuckDuckGo HTML results
    /// page. Returns ranked results (titles, snippets, links) as markdown. The
    /// query is biased toward current results (year appended + past-year date
    /// filter) so "who won the last super bowl" surfaces this year's recap, not a
    /// decade-old page — the difference between a right and a stale answer.
    public static func searchURL(for query: String) -> URL? {
        let augmented = freshnessBiasedQuery(query)
        let encoded = StrictURLEncoder.encode(augmented)
        return URL(string: "\(jinaReaderBase)https://duckduckgo.com/html/?q=\(encoded)&df=y")
    }

    /// Appends the current year to a query that doesn't already name one, so the
    /// search ranks recent pages higher. Pure + deterministic for testing.
    public static func freshnessBiasedQuery(_ query: String, now: Date = Date()) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "\\b(19|20)\\d{2}\\b", options: .regularExpression) != nil {
            return trimmed
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let year = calendar.component(.year, from: now)
        return "\(trimmed) \(year)"
    }

    /// Fetches markdown from a Jina Reader URL, truncated to `maxCharacters` so a
    /// huge page can't blow the model's context. Returns nil on any failure.
    public static func fetchMarkdown(_ url: URL, timeout: TimeInterval = 25, maxCharacters: Int = 6000) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        // Ask Jina to drop images so the markdown is lean + model-friendly.
        request.setValue("none", forHTTPHeaderField: "X-Retain-Images")
        do {
            let (data, response) = try await sharedSession.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            return text.count > maxCharacters ? String(text.prefix(maxCharacters)) : text
        } catch {
            return nil
        }
    }

    /// A keyless fallback search URL (DuckDuckGo Lite via Jina Reader). Used only
    /// when the primary results page comes back empty or rate-limited, so a single
    /// transient hiccup doesn't turn into "i couldn't reach the web".
    public static func fallbackSearchURL(for query: String) -> URL? {
        let augmented = freshnessBiasedQuery(query)
        let encoded = StrictURLEncoder.encode(augmented)
        return URL(string: "\(jinaReaderBase)https://lite.duckduckgo.com/lite/?q=\(encoded)")
    }

    /// Official Bing RSS search feed URL (pure XML, no JS/HTML scraping CAPTCHA).
    /// Used as a clean fallback when DuckDuckGo HTML/Lite via Jina Reader returns a bot gate.
    public static func bingRSSSearchURL(for query: String) -> URL? {
        let augmented = freshnessBiasedQuery(query)
        let encoded = StrictURLEncoder.encode(augmented)
        return URL(string: "https://www.bing.com/search?format=rss&q=\(encoded)")
    }

    public struct RSSSearchItem: Equatable, Sendable {
        public let title: String
        public let link: String
        public let summary: String
    }

    /// Parses `<item><title>...</title><link>...</link><description>...</description></item>`
    /// entries from a standard RSS 2.0 search feed into clean results.
    public static func parseRSSSearchResults(xml: String, maxItems: Int = 6) -> [RSSSearchItem] {
        guard !xml.isEmpty else { return [] }
        let nsXML = xml as NSString
        guard let itemRegex = try? NSRegularExpression(
            pattern: "<item>([\\s\\S]*?)</item>",
            options: [.caseInsensitive]
        ) else {
            return []
        }

        func extractTag(_ tag: String, from block: String) -> String {
            let nsBlock = block as NSString
            guard let regex = try? NSRegularExpression(
                pattern: "<\(tag)>([\\s\\S]*?)</\(tag)>",
                options: [.caseInsensitive]
            ),
                  let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: nsBlock.length)) else {
                return ""
            }
            var raw = nsBlock.substring(with: match.range(at: 1))
            if raw.hasPrefix("<![CDATA[") && raw.hasSuffix("]]>") {
                raw = String(raw.dropFirst(9).dropLast(3))
            }
            return raw
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var items: [RSSSearchItem] = []
        let matches = itemRegex.matches(in: xml, range: NSRange(location: 0, length: nsXML.length))
        for match in matches {
            let block = nsXML.substring(with: match.range(at: 1))
            let title = extractTag("title", from: block)
            let link = extractTag("link", from: block)
            let summary = extractTag("description", from: block)
            guard !title.isEmpty, link.hasPrefix("http") else { continue }
            items.append(RSSSearchItem(title: title, link: link, summary: summary))
            if items.count >= maxItems { break }
        }
        return items
    }

    private static func fetchBingRSSFallback(for query: String) async -> (markdown: String, urls: [String])? {
        guard let url = bingRSSSearchURL(for: query) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/rss+xml, application/xml, text/xml", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await sharedSession.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let xml = String(data: data, encoding: .utf8),
                  !xml.isEmpty else {
                return nil
            }
            let items = parseRSSSearchResults(xml: xml, maxItems: 6)
            guard !items.isEmpty else { return nil }
            let markdown = items.map { item in
                "- [\(item.title)](\(item.link)): \(item.summary)"
            }.joined(separator: "\n")
            return (markdown, items.map(\.link))
        } catch {
            return nil
        }
    }

    /// Searches the web (keyless) and returns content for the model to answer
    /// from. Crucially this is a **two-step** read: it gets the ranked results
    /// page (titles + snippets) AND then *reads the top result pages themselves*
    /// for fresh, full content. Rejects bot-gate/CAPTCHA pages cleanly and falls
    /// back to the official Bing RSS search feed if DuckDuckGo via Jina is gated.
    public static func search(_ query: String) async -> String? {
        func usableMarkdown(_ text: String?) -> String? {
            guard let text, text.count >= 200, !CaptchaGateDetector.isBotGateWebContent(text) else {
                return nil
            }
            return text
        }

        // 1) Ranked results page (snippets + the result links), rejecting bot-gate/CAPTCHA walls.
        var resultsPage = usableMarkdown(
            await fetchMarkdown(searchURL(for: query) ?? URL(fileURLWithPath: "/"), maxCharacters: 4000)
        )
        if resultsPage == nil, let fallbackURL = fallbackSearchURL(for: query) {
            resultsPage = usableMarkdown(await fetchMarkdown(fallbackURL, maxCharacters: 4000))
        }

        var topURLs = Array(extractResultURLs(from: resultsPage ?? "").prefix(2))
        if resultsPage == nil || topURLs.isEmpty,
           let rss = await fetchBingRSSFallback(for: query) {
            resultsPage = rss.markdown
            topURLs = Array(rss.urls.prefix(2))
        }

        // 2) Read the top couple of real result pages for fresh, complete content
        //    (dropping any page that responds with a CAPTCHA / bot gate).
        let pageContents = await withTaskGroup(of: String?.self) { group -> [String] in
            for pageURL in topURLs {
                group.addTask {
                    let page = await read(pageURL, maxCharacters: 3500)
                    guard let page, !page.isEmpty, !CaptchaGateDetector.isBotGateWebContent(page) else {
                        return nil
                    }
                    return page
                }
            }
            var collected: [String] = []
            for await page in group {
                if let page, !page.isEmpty { collected.append(page) }
            }
            return collected
        }

        // 3) Combine: the read page content first (it's the richest + freshest),
        //    then the snippets as backup context.
        var combined = ""
        for content in pageContents {
            combined += "\n\n---\n\(content)"
        }
        if let resultsPage {
            combined += "\n\n--- additional snippets ---\n\(resultsPage)"
        }
        combined = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        return combined.isEmpty ? nil : String(combined.prefix(7000))
    }

    /// Pulls the real destination URLs out of a DuckDuckGo HTML results page
    /// (their links are wrapped as `…/l/?uddg=<percent-encoded-real-url>`), plus
    /// any bare http(s) links, skipping DuckDuckGo's own and obvious non-articles.
    public static func extractResultURLs(from markdown: String) -> [String] {
        var urls: [String] = []
        var seen = Set<String>()

        func consider(_ candidate: String) {
            guard candidate.hasPrefix("http"), candidate.count < 300 else { return }
            let lowered = candidate.lowercased()
            // Skip the search engine's own links and asset/login junk.
            for bad in ["duckduckgo.com", "/l/?", "google.com/search", "bing.com",
                        ".css", ".js", ".png", ".jpg", ".svg", "/login", "/signin"] where lowered.contains(bad) {
                return
            }
            let normalized = candidate.hasSuffix("/") ? String(candidate.dropLast()) : candidate
            if seen.insert(normalized).inserted { urls.append(normalized) }
        }

        // 1) Decode the uddg=<real-url> redirect parameters (DuckDuckGo HTML).
        let nsText = markdown as NSString
        if let regex = try? NSRegularExpression(pattern: "uddg=([^&)\\s\"']+)") {
            for match in regex.matches(in: markdown, range: NSRange(location: 0, length: nsText.length)) {
                let encoded = nsText.substring(with: match.range(at: 1))
                if let decoded = encoded.removingPercentEncoding { consider(decoded) }
            }
        }
        // 2) Plain markdown links as a fallback.
        if let regex = try? NSRegularExpression(pattern: "\\((https?://[^)\\s]+)\\)") {
            for match in regex.matches(in: markdown, range: NSRange(location: 0, length: nsText.length)) {
                consider(nsText.substring(with: match.range(at: 1)))
            }
        }
        return urls
    }

    /// Reads a specific page and returns it as markdown.
    public static func read(_ pageURL: String, maxCharacters: Int = 6000) async -> String? {
        guard let url = readURL(for: pageURL) else { return nil }
        return await fetchMarkdown(url, maxCharacters: maxCharacters)
    }

    // MARK: - Weather (a dedicated, accurate, keyless source)

    /// True when the question is about current weather. General web search results
    /// don't carry live weather data, so these go to a dedicated source instead.
    public static func isWeatherQuery(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("weather") || lowered.contains("forecast")
            || lowered.contains("temperature outside") || lowered.contains("how hot is it")
            || lowered.contains("how cold is it")
    }

    /// Extracts a location from "weather in <place>" / "for <place>" / "at <place>",
    /// or nil to use the user's IP-based location.
    public static func weatherLocation(in text: String) -> String? {
        let lowered = text.lowercased()
        let trailingPunctuation = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!.,;:"))
        for marker in [" in ", " for ", " at "] {
            guard let range = lowered.range(of: marker) else { continue }
            var place = String(lowered[range.upperBound...]).trimmingCharacters(in: trailingPunctuation)
            var changed = true
            while changed {
                changed = false
                for suffix in [" right now", " today", " tonight", " tomorrow", " online",
                               " currently", " like"] {
                    if place.hasSuffix(suffix) {
                        place = String(place.dropLast(suffix.count)).trimmingCharacters(in: trailingPunctuation)
                        changed = true
                    }
                }
            }
            if !place.isEmpty && place.count < 60 { return place }
        }
        return nil
    }

    /// Fetches a concise current-weather report from wttr.in (free, no API key).
    /// `location` nil → the user's IP-based location. Returns a one-line summary
    /// like "San Francisco: Partly cloudy, +61°F (feels like +60°F), humidity 72%".
    public static func weatherReport(forQuery query: String, timeout: TimeInterval = 12) async -> String? {
        let location = weatherLocation(in: query)
        let path = location.map { StrictURLEncoder.encode($0) } ?? ""
        let format = "%l: %C, %t (feels like %f), humidity %h, wind %w"
        let encodedFormat = StrictURLEncoder.encode(format)
        guard let url = URL(string: "https://wttr.in/\(path)?format=\(encodedFormat)") else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("curl/8", forHTTPHeaderField: "User-Agent") // wttr.in returns plain text to curl-like agents
        do {
            let (data, response) = try await sharedSession.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Guard against wttr.in's "Unknown location" / error pages.
            guard !trimmed.isEmpty, trimmed.count < 300,
                  !trimmed.lowercased().contains("unknown location"),
                  trimmed.contains("°") || trimmed.lowercased().contains("humidity") else { return nil }
            return trimmed
        } catch {
            return nil
        }
    }
}
