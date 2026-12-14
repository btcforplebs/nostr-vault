import Foundation

/// The notes the reader chose to show past a muted word ("Show" on a
/// "Hidden: muted word" row). Kept in memory only: an app restart hides them
/// again, as the muted word asks.
@MainActor
final class MutedWordReveal: ObservableObject {
    static let shared = MutedWordReveal()

    @Published private(set) var ids: Set<String> = []

    func reveal(_ id: String) {
        guard !id.isEmpty else { return }
        ids.insert(id)
    }

    func isRevealed(_ id: String) -> Bool { ids.contains(id) }
}
