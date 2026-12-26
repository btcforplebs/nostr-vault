import Foundation

/// Removing a hosted site for good, on every device: a NIP-09 request
/// (kind 5) for its signed file list. The Vaults drop the list when the
/// request reaches them, and each device that hosts the site takes it down
/// (`NsiteHost`, `NsitePhoneHost`). Pure, so MediaLogicTests checks it.
struct NsiteDeletes: Equatable {
    static let kind = 5

    /// File lists deleted by id, and by address with the newest request's date.
    private var ids: Set<String> = []
    private var addresses: [String: Int64] = [:]

    static func address(account: String, d: String) -> String {
        "\(NsiteHostLogic.kind(forSite: d)):\(account):\(d)"
    }

    /// The request's tags. The address covers every version up to the
    /// request's date; the ids are for a root site, which has no `d` for the
    /// Vault to find it by.
    static func tags(account: String, d: String, ids: [String]) -> [[String]] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.map { ["e", $0] }
            + [["a", address(account: account, d: d)], ["k", String(NsiteHostLogic.kind(forSite: d))]]
    }

    /// One request signed by `account`; any other event changes nothing.
    mutating func add(kind: Int, pubkey: String, createdAt: Int64, tags: [[String]], account: String) {
        guard kind == Self.kind, pubkey == account else { return }
        for t in tags where t.count > 1 {
            if t[0] == "e" { ids.insert(t[1]) }
            if t[0] == "a" { addresses[t[1]] = max(addresses[t[1]] ?? 0, createdAt) }
        }
    }

    /// Whether this version is deleted. A site published again after the
    /// request is a new one, and stays.
    func covers(account: String, d: String, version: NsiteVersion) -> Bool {
        if ids.contains(version.id) { return true }
        guard let at = addresses[Self.address(account: account, d: d)] else { return false }
        return version.createdAt <= at
    }
}
