import Foundation

/// A message in one line of words, the same in the Messages list, a quoted
/// reply and a notification: links read as "Article" or "Post", people as
/// `@Name` from names already known, and a message that is only a picture as
/// "Photo". Never a code, never a file's key, and never empty for a message
/// that holds something. Nothing is looked up.
enum MessagePreview {
    /// `replyTo` is the id of the message it answers (`MessageLinks.withoutParentCode`);
    /// `types` what its links are when their path doesn't say.
    static func text(_ content: String, replyTo: String? = nil, types: [String: String] = [:],
                     names: [String: String] = [:]) -> String {
        let split = DMAttachment.split(MessageLinks.withoutParentCode(content, replyTo: replyTo),
                                       withVideos: true, types: types)
        let words = MessageLinks.readable(split.text, names: names)
        guard words.allSatisfy(\.isWhitespace) else { return words }
        let media = split.images + split.videos
        if let sealed = media.first.flatMap({ DMFile.parseLink($0.absoluteString) }), !sealed.isImage, !sealed.isVideo {
            return String(localized: "File")
        }
        if !split.videos.isEmpty { return String(localized: "Video") }
        return split.images.isEmpty ? "" : String(localized: "Photo")
    }
}
