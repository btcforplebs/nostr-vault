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

    /// Under the waiting posts: the stopped ones don't send themselves.
    static func footer(_ posts: [QueuedMediaPost]) -> String {
        let stopped = "Stopped posts are only sent when you tap Try sending now."
        let trying = "try again by themselves, less often each time, and stop after a while so they don't use up your data."
        let saved = "The photos and videos are saved on this device. "
        if posts.allSatisfy(\.needsUser) { return saved + stopped }
        return saved + (posts.contains(where: \.needsUser) ? "\(stopped) The others \(trying)" : "These posts \(trying)")
    }

    static func title(_ post: QueuedMediaPost) -> String {
        let text = post.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty else { return text }
        return post.media.count == 1 ? "1 photo or video" : "\(post.media.count) photos or videos"
    }
}
