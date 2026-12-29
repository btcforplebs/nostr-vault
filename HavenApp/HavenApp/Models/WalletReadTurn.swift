import Foundation

/// Which wallet read the balance on screen waits for. A read started for one
/// wallet says nothing about the next: its answer, its error and its spinner
/// all end when the wallet changes. No app state, so MediaLogicTests runs it.
struct WalletReadTurn: Equatable {
    private var turn = 0
    private(set) var loading = false

    /// Starts a read, or nil while one for the same wallet is running.
    mutating func start() -> Int? {
        guard !loading else { return nil }
        turn += 1
        loading = true
        return turn
    }

    /// Another wallet is on screen: a read still running no longer counts.
    mutating func walletChanged() {
        turn += 1
        loading = false
    }

    /// Ends a read. False when it was for a wallet no longer on screen, so
    /// nothing it found may be shown.
    mutating func finish(_ read: Int) -> Bool {
        guard read == turn else { return false }
        loading = false
        return true
    }
}
