import Foundation

/// Which accounts stream sats, by lowercase hex pubkey. Each account has its
/// own switch, off until it is turned on there; the rate and the limits stay
/// one set for the device. Pure. Android twin
/// `service/audio/ValueStreamSwitches.kt`.
struct ValueStreamSwitches: Equatable {
    private(set) var on: [String: Bool] = [:]

    static let key = "valueStream.accounts"
    static let settingsKey = "valueStream.settings"

    /// Before each account had its own there was one switch for all. Every
    /// account on the device at the update (`accounts`) keeps what it said.
    /// Runs as the app starts, before an account can be added, so one added
    /// later starts off. Does nothing once it has run.
    static func convertOnce(accounts: Set<String>, defaults: UserDefaults = .standard) {
        guard defaults.dictionary(forKey: key) == nil, oldSwitch(defaults) else { return }
        ValueStreamSwitches(on: Dictionary(uniqueKeysWithValues: accounts.map { ($0.lowercased(), true) })).save(defaults)
    }

    /// Nil while the old switch is on and couldn't be converted, as when the
    /// accounts could not be read. Streaming stays off until then.
    static func saved(_ defaults: UserDefaults) -> ValueStreamSwitches? {
        if let on = defaults.dictionary(forKey: key) as? [String: Bool] { return ValueStreamSwitches(on: on) }
        return oldSwitch(defaults) ? nil : ValueStreamSwitches(on: [:])
    }

    func save(_ defaults: UserDefaults) { defaults.set(on, forKey: Self.key) }

    /// Factory Reset. Both go: with only the switches gone, a device setting that
    /// still said on from before the update would turn everyone's on again.
    static func forgetAll(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: settingsKey)
    }

    private static func oldSwitch(_ defaults: UserDefaults) -> Bool {
        defaults.data(forKey: settingsKey)
            .flatMap { try? JSONDecoder().decode(ValueStreamLedger.Settings.self, from: $0) }?.enabled == true
    }

    func isOn(_ account: String) -> Bool { !account.isEmpty && on[account.lowercased()] == true }

    mutating func set(_ value: Bool, account: String) {
        guard !account.isEmpty else { return }
        on[account.lowercased()] = value
    }
}
