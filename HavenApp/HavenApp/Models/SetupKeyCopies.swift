import CryptoKit
import Foundation

/// Encrypted copies of the keys setup replaced or removed, in a file beside
/// config.json. Only an ncryptsec and its npub: a plain key is refused. A
/// factory reset and Delete Account clear the file with the rest of the folder.
struct SetupKeyCopies {
    static let fileName = "setup-replaced-keys.json"

    let url: URL

    struct Entry: Codable, Equatable {
        /// The key's own account; the one saved beside it when the key could
        /// not be opened.
        let npub: String
        let ncryptsec: String
        let savedAt: Int64
    }

    enum Refused: Error { case notEncrypted }

    func entries() throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
    }

    /// Throws when the copy is not safely on disk; the caller then leaves the
    /// key where it is.
    func add(npub: String, ncryptsec: String, now: Date = Date()) throws {
        guard ncryptsec.lowercased().hasPrefix("ncryptsec1") else { throw Refused.notEncrypted }
        var all: [Entry]
        do {
            all = try entries()
        } catch {
            // Never written over: it may hold the only copy of a key.
            let aside = url.appendingPathExtension("unreadable-\(Int(now.timeIntervalSince1970))")
            try FileManager.default.moveItem(at: url, to: aside)
            all = []
        }
        guard !all.contains(where: { $0.ncryptsec == ncryptsec }) else { return }
        all.append(Entry(npub: npub, ncryptsec: ncryptsec, savedAt: Int64(now.timeIntervalSince1970)))
        try PrivateFile.write(JSONEncoder().encode(all), to: url)
    }

    /// The keychain name for a copy's password, so a key locked with a
    /// password the app made can still be opened. One per copy: no later copy
    /// can put another password over it.
    static func passwordAccount(ncryptsec: String) -> String {
        "setup-replaced-key-" + SHA256.hash(data: Data(ncryptsec.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
