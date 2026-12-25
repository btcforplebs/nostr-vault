import Foundation

/// Which accounts stream sats, by lowercase hex pubkey. Each account has its
/// own switch, off until it is turned on there; the rate and the limits stay
/// one set for the device. Pure. Android twin
/// `service/audio/ValueStreamSwitches.kt`.
struct ValueStreamSwitches: Equatable {
    private(set) var on: [String: Bool]

    /// `saved` once each account has its own. Before that there was one switch
    /// for all (`old`), and every account on the device keeps what it said.
    /// Nil while the accounts aren't known yet: ask again later, streaming
    /// stays off until then.
    static func load(saved: [String: Bool]?, old: Bool, accounts: Set<String>) -> ValueStreamSwitches? {
        if let saved { return ValueStreamSwitches(on: saved) }
        guard !accounts.isEmpty else { return nil }
        return ValueStreamSwitches(on: old ? Dictionary(uniqueKeysWithValues: accounts.map { ($0.lowercased(), true) }) : [:])
    }

    func isOn(_ account: String) -> Bool { !account.isEmpty && on[account.lowercased()] == true }

    mutating func set(_ value: Bool, account: String) {
        guard !account.isEmpty else { return }
        on[account.lowercased()] = value
    }
}
