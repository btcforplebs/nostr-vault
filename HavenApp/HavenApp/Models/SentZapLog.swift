import Foundation

/// One zap this device paid: when, how much, and the payment hash that joins
/// it to its receipt and to the wallet's history. No names, no posts.
struct SentZap: Codable, Equatable {
    /// Epoch seconds, when the wallet said it was paid.
    var at: Int
    var sats: Int
    var paymentHash: String
}

/// The zaps sent in Nostr Vault on this device, for the Dashboard's
/// "sats you zapped". One file per account, on this device only: never
/// published, left out of iCloud and Finder backups, and not part of any
/// export or log. Entries older than 48 hours are dropped at every read and
/// write. The file is named after the account's hex pubkey, so Delete Account
/// erases it with the account's other files (`AccountDataSweep`), and a
/// factory reset with everything else.
enum SentZapLog {
    static let keep: TimeInterval = 48 * 60 * 60
    /// One at a time: two zaps settling together must both be kept.
    private static let queue = DispatchQueue(label: "sentzaplog", qos: .utility)

    static func fileName(account hex: String) -> String { "zaps_sent_\(hex.lowercased()).json" }

    /// `entries` with `zap` added, nothing older than 48 hours, and each
    /// payment once (the first time it was written wins).
    static func adding(_ zap: SentZap, to entries: [SentZap], now: Int) -> [SentZap] {
        pruned(entries.contains { $0.paymentHash == zap.paymentHash } ? entries : entries + [zap], now: now)
    }

    static func pruned(_ entries: [SentZap], now: Int) -> [SentZap] {
        entries.filter { $0.at > now - Int(keep) && $0.sats > 0 && !$0.paymentHash.isEmpty }
    }

    /// Called where a zap is confirmed paid, with the invoice that was paid.
    static func record(account hex: String, sats: Int, invoice: String, at now: Date = Date(),
                       in dir: URL? = nil) {
        guard isAccount(hex), sats > 0 else { return }
        let zap = SentZap(at: Int(now.timeIntervalSince1970), sats: sats,
                          paymentHash: DashboardZaps.key(invoice: invoice))
        queue.async {
            guard let url = url(account: hex, in: dir) else { return }
            let kept = adding(zap, to: read(url), now: zap.at)
            guard let data = try? JSONEncoder().encode(kept) else { return }
            try? PrivateFile.write(data, to: url)
        }
    }

    static func load(account hex: String, now: Date = Date(), in dir: URL? = nil) -> [SentZap] {
        guard isAccount(hex) else { return [] }
        return queue.sync {
            guard let url = url(account: hex, in: dir) else { return [] }
            return pruned(read(url), now: Int(now.timeIntervalSince1970))
        }
    }

    private static func read(_ url: URL) -> [SentZap] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SentZap].self, from: data)) ?? []
    }

    private static func isAccount(_ hex: String) -> Bool {
        hex.count == 64 && hex.allSatisfy(\.isHexDigit)
    }

    private static func url(account hex: String, in dir: URL?) -> URL? {
        let fm = FileManager.default
        guard let dir = dir ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Haven", isDirectory: true) else { return nil }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName(account: hex))
    }
}
