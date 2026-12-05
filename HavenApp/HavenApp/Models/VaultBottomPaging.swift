import Foundation

/// The Vault list's bottom row asking for more (V-A13). The row's onAppear
/// fires once; when a fetch was running then, the ask was dropped and the
/// list sat at the bottom until the row was scrolled off and back. Now the
/// ask waits and runs when the fetch ends. Android twin: VaultPaging.kt (#3069).
struct VaultBottomPaging {
    enum Step: Equatable {
        /// More of what is already read can be shown.
        case showMore
        /// Read older from the relay now.
        case fetchOlder
        /// A fetch is running: ask again when it ends.
        case wait
    }

    private(set) var waiting = false

    /// The bottom row came on screen.
    mutating func reachedBottom(shown: Int, cap: Int, fetching: Bool) -> Step {
        if shown >= cap { waiting = false; return .showMore }
        waiting = fetching
        return fetching ? .wait : .fetchOlder
    }

    /// The running fetch ended: true when a bottom ask was waiting on it.
    mutating func fetchEnded() -> Bool {
        defer { waiting = false }
        return waiting
    }

    /// The list changed under the ask (account switch, another page).
    mutating func reset() { waiting = false }
}
