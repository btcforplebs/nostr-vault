import Foundation

/// "N in your Vault" was tapped on the WoT page: the Vault opens with its
/// search running for the same words. As `SearchFocusRequest`: a Vault that
/// isn't built yet reads the request when it appears, and one left behind
/// goes stale.
@MainActor
enum VaultSearchRequest {
    private static var pending: (query: String, at: ContinuousClock.Instant)?

    static func open(query: String) {
        pending = (query, .now)
        NotificationCenter.default.post(name: .havenOpenVaultSearch, object: nil)
    }

    /// The words to search, once per request, and only while it is fresh.
    static func take() -> String? {
        defer { pending = nil }
        guard let pending, pending.at.duration(to: .now) < .seconds(3) else { return nil }
        return pending.query
    }
}
