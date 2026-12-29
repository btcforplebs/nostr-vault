import Foundation

/// The ranking saved as a file for the web app, which has no other way to
/// get it (My Web › Desktop Vault, the Mac's Trust ranking card). It is the
/// engine's own `wot_rank_<account>.json`, byte for byte.
enum RankFile {
    /// `account`'s file in `dir`, when it checks out (`TrustRankCopy.parse`),
    /// written to a folder of its own under `temp`, named so
    /// `TempFileSweep` clears one left behind by a killed app. nil: nothing to save.
    static func prepare(account: String, in dir: URL, temp: URL = FileManager.default.temporaryDirectory) -> URL? {
        guard account.count == 64,
              let data = try? Data(contentsOf: dir.appendingPathComponent(TrustRankCopy.fileName(account: account))),
              let copy = TrustRankCopy.parse(data, account: account) else { return nil }
        let folder = temp.appendingPathComponent("share-ranking-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent(name(builtAt: copy.builtAt))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    /// Deletes what `prepare` wrote.
    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// Dated by when it was ranked, and without the account's key.
    static func name(builtAt: Int64, zone: TimeZone = .current) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = zone
        day.dateFormat = "yyyy-MM-dd"
        return "Nostr Vault ranking \(day.string(from: Date(timeIntervalSince1970: TimeInterval(builtAt)))).json"
    }
}
