import Foundation

// MARK: - Data Model

struct LinkPreviewMetadata: Codable, Equatable {
    let url: URL
    let title: String?
    let description: String?
    let imageURL: URL?
    let siteName: String?
    /// The channel, for a YouTube video.
    var author: String? = nil
}

/// Reads a page's OpenGraph tags, or its `<title>` when it has none.
enum LinkPreviewTags {
    // OG meta tag patterns
    private static let ogPropertyRegex = try! NSRegularExpression(
        pattern: #"<meta\s+[^>]*property\s*=\s*["']og:(\w+)["'][^>]*content\s*=\s*["']([^"']*)["'][^>]*/?\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let ogContentFirstRegex = try! NSRegularExpression(
        pattern: #"<meta\s+[^>]*content\s*=\s*["']([^"']*)["'][^>]*property\s*=\s*["']og:(\w+)["'][^>]*/?\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let titleRegex = try! NSRegularExpression(
        pattern: #"<title[^>]*>([^<]+)</title>"#,
        options: .caseInsensitive
    )

    static func parse(_ html: String, sourceURL: URL) -> LinkPreviewMetadata? {
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        var ogData: [String: String] = [:]

        // Parse <meta property="og:X" content="Y">
        for match in Self.ogPropertyRegex.matches(in: html, range: range) {
            let property = ns.substring(with: match.range(at: 1)).lowercased()
            let content = ns.substring(with: match.range(at: 2))
            if !content.isEmpty {
                ogData[property] = content
            }
        }

        // Parse <meta content="Y" property="og:X"> (reversed attribute order)
        for match in Self.ogContentFirstRegex.matches(in: html, range: range) {
            let content = ns.substring(with: match.range(at: 1))
            let property = ns.substring(with: match.range(at: 2)).lowercased()
            if !content.isEmpty && ogData[property] == nil {
                ogData[property] = content
            }
        }

        // Fallback: <title> tag
        var fallbackTitle: String?
        if let match = Self.titleRegex.firstMatch(in: html, range: range) {
            fallbackTitle = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let title = ogData["title"] ?? fallbackTitle
        let description = ogData["description"]
        let siteName = ogData["site_name"]

        // Require at least a title for a useful preview
        guard title != nil else { return nil }

        var imageURL: URL?
        if let imageString = ogData["image"], !imageString.isEmpty {
            if imageString.hasPrefix("http") {
                imageURL = URL(string: imageString)
            } else if imageString.hasPrefix("//") {
                imageURL = URL(string: "https:" + imageString)
            } else if imageString.hasPrefix("/") {
                // Relative URL — resolve against source
                var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false)
                components?.path = imageString
                components?.query = nil
                imageURL = components?.url
            }
        }

        // OG values are HTML attribute contents, so they arrive encoded
        // ("Bob&#39;s blog"). Decode before they reach a Text view.
        return LinkPreviewMetadata(
            url: sourceURL,
            title: title.map(HTMLEntities.decode),
            description: description.map(HTMLEntities.decode),
            imageURL: imageURL,
            siteName: siteName.map(HTMLEntities.decode)
        )
    }
}
