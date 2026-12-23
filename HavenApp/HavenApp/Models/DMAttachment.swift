import Foundation

/// Photos and videos in direct messages. A photo or video is uploaded to Blossom and its URL sent
/// as part of an ordinary DM — NIP-17 or NIP-04 — exactly as Android's
/// DMThreadViewModel does, so a photo sent from either app arrives in the other
/// as the same message.
enum DMAttachment {
    /// The message to send: the typed text, then the photo's URL on its own
    /// line. Android builds it the same way.
    static func content(text: String, imageURL: URL?) -> String {
        content(text: text, mediaURL: imageURL)
    }

    /// The same for a photo or a video: the typed text, then its URL.
    static func content(text: String, mediaURL: URL?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mediaURL else { return trimmed }
        return trimmed.isEmpty ? mediaURL.absoluteString : trimmed + "\n" + mediaURL.absoluteString
    }

    /// A video's link as it is sent: its Blossom URL with the file's
    /// extension, so the other app (which tells videos by extension) shows
    /// it as a video, not a bare link.
    static func videoLink(_ url: URL, extension ext: String) -> URL {
        url.pathExtension.isEmpty && !ext.isEmpty ? url.appendingPathExtension(ext) : url
    }

    /// `audio` holds only locked files; a plain audio link stays in the text (`MessageLinks`).
    typealias Parts = (text: String, images: [URL], videos: [URL], audio: [URL])

    /// `parts` for a chat with no file tiles (a relay group): a locked file is named under the words. Locked audio keeps its row.
    static func namingFiles(_ parts: Parts) -> Parts {
        func isFile(_ url: URL) -> Bool { DMFile.isLink(url.absoluteString) }
        let files = (parts.images + parts.videos).filter(isFile)
        guard !files.isEmpty else { return parts }
        let names = files.map { DMFile.displayText($0.absoluteString) }
        return (([parts.text] + names).filter { !$0.isEmpty }.joined(separator: "\n"),
                parts.images.filter { !isFile($0) }, parts.videos.filter { !isFile($0) }, parts.audio)
    }

    /// What Copy takes: the words, and a locked file's name instead of its link.
    static func copyText(_ parts: Parts) -> String {
        let locked = (parts.images + parts.videos + parts.audio).map(\.absoluteString).filter(DMFile.isLink)
        return ([parts.text] + locked.map(DMFile.displayText)).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A received message split for display: the photos it links, in order and
    /// without repeats, and the text with those links taken out. Only http(s)
    /// links whose path ends in an image or GIF extension count — anything
    /// else stays in the text as the sender wrote it. `withVideos` also takes
    /// out video links (DMs show them as videos; Live chat keeps them as text). A locked file link
    /// (DMFile, `#nv-dm=`) counts as a photo, or a video when its type says so, whatever its path (even without
    /// `withVideos`: its key must never show as text); the bubble opens it with its key.
    ///
    /// `types` (url → MIME, `ChatMediaTypes`) makes a link with no extension a photo (`image/*`) or a video
    /// (`video/*`, with `withVideos`) too. A link wrapped in `<>`, `()` or `[]`, or followed by `,` `.` `!` `?` `;` `:`,
    /// counts as the link inside.
    static func split(_ content: String, withVideos: Bool = false,
                      types: [String: String] = [:]) -> Parts {
        let content = DMFile.separated(content)
        var images: [URL] = []
        var videos: [URL] = []
        var audio: [URL] = []
        let lines = content.components(separatedBy: "\n").compactMap { line -> String? in
            var kept: [Substring] = []
            var removedAny = false
            for word in line.split(separator: " ", omittingEmptySubsequences: false) {
                if DMFile.isLink(String(word)), let sealed = DMFile.parseLink(String(word)), let url = URL(string: String(word)) {
                    // A locked (kind 15) file: a video or photo the bubble decrypts, never text with its key.
                    if sealed.isAudio {
                        // A row that opens it when played; past the last row, its name.
                        if audio.count < MessageLinks.maxCards {
                            if !audio.contains(url) { audio.append(url) }
                        } else if !audio.contains(url) { kept.append(Substring(String(localized: "Audio"))) }
                    } else if sealed.isVideo {
                        if !videos.contains(url) { videos.append(url) }
                    } else if !images.contains(url) { images.append(url) }
                    removedAny = true
                } else if let url = imageURL(trimmedLink(String(word))) {
                    if !images.contains(url) { images.append(url) }
                    removedAny = true
                } else if withVideos, let url = mediaURL(trimmedLink(String(word)), extensions: SupportedMediaFormats.videoExtensions) {
                    if !videos.contains(url) { videos.append(url) }
                    removedAny = true
                } else if let (url, isVideo) = typed(trimmedLink(String(word)), types: types), withVideos || !isVideo {
                    if isVideo {
                        if !videos.contains(url) { videos.append(url) }
                    } else if !images.contains(url) { images.append(url) }
                    removedAny = true
                } else {
                    kept.append(word)
                }
            }
            guard removedAny else { return line }
            let rest = kept.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        guard !images.isEmpty || !videos.isEmpty || !audio.isEmpty else { return (content, [], [], []) }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), images, videos, audio)
    }

    /// A word without the brackets or sentence punctuation around a link.
    static func trimmedLink(_ word: String) -> String {
        var token = word.trimmingCharacters(in: .whitespacesAndNewlines)
        // Native storage, and one pass from each end.
        token.makeContiguousUTF8()
        guard let first = token.firstIndex(where: { !"<([".contains($0) }),
              let last = token.lastIndex(where: { !">)],.!?;:".contains($0) }), first <= last else { return "" }
        return String(token[first...last])
    }

    /// A link `types` names as a photo or video, as it is shown (`ChatMediaTypes.displayURL`).
    private static func typed(_ token: String, types: [String: String]) -> (URL, Bool)? {
        guard !types.isEmpty, let mime = types[token], let url = URL(string: token),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host?.isEmpty == false
        else { return nil }
        if mime.hasPrefix("image/") { return (ChatMediaTypes.displayURL(url, mime: mime), false) }
        if mime.hasPrefix("video/") { return (ChatMediaTypes.displayURL(url, mime: mime), true) }
        return nil
    }

    private static func imageURL(_ word: String) -> URL? {
        mediaURL(word, extensions: SupportedMediaFormats.imageOrGifExtensions)
    }

    private static func mediaURL(_ word: String, extensions: Set<String>) -> URL? {
        let token = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: token),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false,
              extensions.contains(url.pathExtension.lowercased())
        else { return nil }
        return url
    }
}
