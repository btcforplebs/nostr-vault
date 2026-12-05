import Foundation

/// Counts in podcast tiles and pages: "1 episode", "2 episodes".
enum PodcastCountText {
    static func episodes(_ n: Int) -> String {
        n == 1 ? "1 episode" : "\(n) episodes"
    }
}
