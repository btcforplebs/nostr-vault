import Foundation

/// The notes and threads the reader chose to show past a muted word. Kept in
/// memory only: an app restart hides them again, as the muted word asks.
@MainActor
final class MutedWordReveal: ObservableObject {
    static let shared = MutedWordReveal()

    /// "Show" on a "Hidden: muted word" row.
    @Published private(set) var ids: Set<String> = []
    /// "Show" on a thread's row in the feed (`MutedThreadFold`), by the
    /// thread's first post id, until the reader leaves that feed. A thread
    /// page keeps its own.
    @Published private(set) var threads: Set<String> = []

    func reveal(_ id: String) {
        guard !id.isEmpty else { return }
        ids.insert(id)
    }

    func revealThread(_ rootId: String) {
        guard !rootId.isEmpty else { return }
        threads.insert(rootId)
    }

    /// Another feed or account: its threads fold again.
    func leaveFeed() {
        if !threads.isEmpty { threads = [] }
    }

    func isRevealed(_ id: String) -> Bool { ids.contains(id) }

    func isThreadRevealed(_ rootId: String) -> Bool { threads.contains(rootId) || ids.contains(rootId) }
}
