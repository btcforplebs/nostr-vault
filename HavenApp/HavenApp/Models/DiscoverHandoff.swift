import Foundation

/// "Your web of trust is built" opens Discover, then the Feeds tutorial and
/// later the notification prompt. Both used to land on Discover at once,
/// over a blank screen, before it had any posts (first-run report
/// 2026-12-03, Apple-7). They wait now until Discover draws its first rows,
/// as web does (main.jsx, notesShown). While waiting nothing else may start
/// (`holds` feeds TutorialCenter.held, which the notification ask reads).
/// Android: FillYourVaultCoordinator.kt goToDiscover.
struct DiscoverHandoff: Equatable {
    /// The tutorial to start once Discover shows posts; nil when none waits.
    private(set) var waiting: TutorialID?
    /// Opened, waiting for rows; also true with no next tutorial, so the
    /// notification prompt still waits for the posts.
    private(set) var holds = false

    mutating func open(next: TutorialID?) {
        waiting = next
        holds = true
    }

    /// The feed drew `rows` rows in Discover (`onDiscover`) or another feed.
    /// Returns the tutorial to start now, if any.
    mutating func rowsShown(_ rows: Int, onDiscover: Bool) -> TutorialID? {
        guard holds, onDiscover, rows > 0 else { return nil }
        let next = waiting
        waiting = nil
        holds = false
        return next
    }

    /// Account switch or the guide reset: drop the wait.
    mutating func cancel() {
        waiting = nil
        holds = false
    }
}
