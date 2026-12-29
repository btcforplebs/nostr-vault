import Foundation

/// The "being deleted" note Delete Account leaves beside config.json before it
/// changes anything: the npubs whose removal has begun. If the app is killed
/// halfway, the next launch finds the note and finishes
/// (`ConfigService.finishRemovals`). Gone once everything of the account is.
struct AccountRemovalNotes {
    static let fileName = "account_removals.json"

    private let url: URL?
    private(set) var npubs: [String] = []

    /// Nowhere to write: before the folder is known.
    init() { url = nil }

    init(folder: URL) {
        let url = folder.appendingPathComponent(Self.fileName)
        self.url = url
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([String].self, from: data) else { return }
        npubs = saved
    }

    mutating func add(_ npub: String) {
        guard !npubs.contains(npub) else { return }
        npubs.append(npub)
        write()
    }

    mutating func remove(_ npub: String) {
        guard npubs.contains(npub) else { return }
        npubs.removeAll { $0 == npub }
        write()
    }

    /// Factory Reset.
    mutating func removeAll() {
        npubs = []
        write()
    }

    /// An account that is on the device (added again, or now the main one) is
    /// not being deleted. Call it before `config` is written: the other way
    /// round, a kill in between would delete the account just added.
    mutating func cancel(for config: HavenConfig) {
        guard !npubs.isEmpty else { return }
        for npub in npubs where config.lists(npub) { remove(npub) }
    }

    private func write() {
        guard let url else { return }
        if npubs.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else if let data = try? JSONEncoder().encode(npubs) {
            try? PrivateFile.write(data, to: url)
        }
    }
}

/// The order of a removal once config.json is to be without the account.
/// Every step can run again, so a launch after a kill runs them all.
struct AccountRemovalFinish {
    /// config.json and the vault's list, read back, no longer name it.
    let isSaved: () -> Bool
    let cleanCopies: () -> Bool
    /// The key's password and the signer's client key. False: the keychain refused.
    let deleteSecrets: () -> Bool
    /// Message files, caches and settings named after it.
    let deleteFiles: () -> Void
    let clearNote: () -> Void

    /// The note goes last, and only when nothing was refused.
    func run() {
        guard isSaved() else { return }
        let cleaned = cleanCopies()
        let deleted = deleteSecrets()
        deleteFiles()
        if cleaned, deleted { clearNote() }
    }
}
