import Foundation

/// The store's version at each Vault read's last whole answer (V-A12, the
/// Apple half of #3081). Every Vault entry and tick re-read the whole window
/// from the store (Logen 11-14: a note stored late, dated before the newest
/// held, must show); with the version passed as `if_not`, the engine answers
/// "unchanged" and no rows when nothing was written since, and the whole
/// window when anything was.
///
/// A version is held per read (account, events generation, filters): a reset
/// or an account switch dropped the rows it answered, so the next read of
/// that kind is whole again.
struct VaultStoreSince {
    private var held: [String: String] = [:]

    /// The key a read's version is held under.
    static func key(owner: String, generation: Int, filters: [[String: Any]]) -> String {
        let body = (try? JSONSerialization.data(withJSONObject: filters, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return "\(owner.lowercased())|\(generation)|\(body)"
    }

    /// The version to send as `if_not`: nil unless the rows of the last
    /// answer are still held, so an empty screen always reads whole.
    func ifNot(_ key: String, holdingRows: Bool) -> String? {
        holdingRows ? held[key] : nil
    }

    /// After an answer was taken: its version (nil from an older engine,
    /// which then always reads whole).
    mutating func took(_ key: String, version: String?) {
        held[key] = version
    }

    mutating func forget() {
        held.removeAll()
    }
}

/// One QueryVaultC answer: its rows, the store version they were read at,
/// and whether the engine answered "unchanged" (no rows; nothing new since
/// the `if_not` version).
struct VaultStoreRead {
    let rows: [[String: Any]]
    let version: String?
    let unchanged: Bool

    /// Nil for an error (not ready included) or a bad answer, like
    /// VaultStoreAnswer.rows.
    init?(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil,
              let events = object["events"] as? [[String: Any]] else { return nil }
        rows = events
        version = (object["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        unchanged = object["unchanged"] as? Bool ?? false
    }

    /// The request body: the filters, plus `if_not` when a version is held.
    static func request(filters: [[String: Any]], ifNot: String?) -> String? {
        var body: [String: Any] = ["filters": filters]
        if let ifNot { body["if_not"] = ifNot }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
