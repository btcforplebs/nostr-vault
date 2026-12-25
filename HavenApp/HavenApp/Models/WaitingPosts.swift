import Foundation

/// The words for posts held back until their photo or video is on a public
/// media server (`QueuedMediaPost`).
enum WaitingPosts {
    /// The feed's line; nil with nothing waiting.
    static func line(_ posts: [QueuedMediaPost]) -> String? {
        guard !posts.isEmpty else { return nil }
        let stopped = posts.filter(\.needsUser).count
        if stopped > 0 {
            return stopped == 1 ? "1 post couldn't be sent and needs you" : "\(stopped) posts couldn't be sent and need you"
        }
        return posts.count == 1 ? "1 post is waiting for its photo or video to upload"
            : "\(posts.count) posts are waiting for their photos or videos to upload"
    }

    static func title(_ post: QueuedMediaPost) -> String {
        let text = post.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty else { return text }
        return post.media.count == 1 ? "1 photo or video" : "\(post.media.count) photos or videos"
    }
}
