import Foundation

/// Old notes an account liked, reposted or bookmarked in public, fetched from
/// relays for the Vault's search because this device no longer held them.
/// One file per account in Caches, named by its key, so an account wipe
/// (`AppDataWipe`) removes it. Private bookmarks are never written here.
actor LikedNoteCache {
    static let shared = LikedNoteCache(root: defaultRoot)

    /// Notes kept per account, newest first.
    static let limit = 3000

    private let root: URL?
    init(root: URL?) { self.root = root }

    private static var defaultRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "HavenApp", isDirectory: true)
            .appendingPathComponent("LikedNotes", isDirectory: true)
    }

    private func file(_ account: String) -> URL? {
        guard account.count == 64, account.allSatisfy(\.isHexDigit) else { return nil }
        return root?.appendingPathComponent("\(account).json")
    }

    func notes(of account: String) -> [NostrEvent] {
        guard let file = file(account), let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([NostrEvent].self, from: data)) ?? []
    }

    func save(_ notes: [NostrEvent], of account: String) {
        guard let root, let file = file(account) else { return }
        let kept = notes.sorted { $0.created_at > $1.created_at }.prefix(Self.limit)
        guard !kept.isEmpty else { try? FileManager.default.removeItem(at: file); return }
        guard let data = try? JSONEncoder().encode(Array(kept)) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
