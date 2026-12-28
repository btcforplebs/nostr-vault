import CryptoKit
import Foundation

/// Accounts deleted on this device, for the ask about brought-over accounts
/// (`CopyAccountsSync`). Deleting an account takes its key out of every
/// setting, and `copy-accounts.json` still listed it, so the next launch
/// offered it as if another device had brought it.
///
/// Another linked device may still have the account and send it again: that
/// list is its own business, nothing is changed there. So this device keeps a
/// one-way mark of the deleted key, not the key, and does not ask.
/// Runs inside `ConfigService.init` too: it needs nothing from the services.
enum DeletedCopyAccounts {
    static let settledKey = "copyAccounts.settled"
    static let marksKey = "copyAccounts.deletedMarks"

    static func mark(_ hex: String) -> String {
        SHA256.hash(data: Data("nostrvault deleted account \(hex.lowercased())".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Delete Account: out of this device's list, and marked.
    static func forget(hex: String, folder: URL, defaults: UserDefaults = .standard) {
        let marks = Set(defaults.stringArray(forKey: marksKey) ?? []).union([mark(hex)])
        defaults.set(marks.sorted(), forKey: marksKey)
        drop(hex: hex, folder: folder)
    }

    /// The other accounts stay as they are, names and order.
    private static func drop(hex: String, folder: URL) {
        let url = folder.appendingPathComponent(CopyAccounts.fileName)
        guard let data = try? Data(contentsOf: url) else { return }
        // A file the check refuses is used by nobody; it may still name the account.
        let all = (try? CopyAccounts.check(data).get()) ?? []
        let kept = all.filter { MeshPairing.npubHex($0.npub)?.lowercased() != hex.lowercased() }
        guard all.isEmpty || kept.count < all.count else { return }
        if let next = CopyAccounts.fileData(kept, updatedAt: Int64(Date().timeIntervalSince1970)),
           (try? next.write(to: url, options: [.atomic])) != nil { return }
        // Nobody left in it, or the disk is full.
        try? FileManager.default.removeItem(at: url)
    }

    static func isDeleted(_ hex: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: marksKey) ?? []).contains(mark(hex))
    }

    /// Factory Reset: no account's key or mark stays.
    static func forgetAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: settledKey)
        defaults.removeObject(forKey: marksKey)
    }
}
