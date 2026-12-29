import Foundation
import Combine

/// The copies of each account's follow list saved on this device, one each
/// time it changes. Shown and restored on the follows page of List backups
/// (FollowCopiesSections); the feed also starts from the newest one.
@MainActor
class FollowingBackupService: ObservableObject {
    static let shared = FollowingBackupService()

    @Published var snapshots: [FollowingSnapshot] = []

    private var loadedAccountKey: String = ""
    /// False while the loaded account's file is there but was not read: it is
    /// locked, or damaged and could not be set aside. Nothing is saved over it.
    private var fileIsReady = true
    /// Where the files are; nil: the app's own folder.
    private let directory: URL?
    /// One at a time, so an older save can't land after a newer one.
    private let writes = DispatchQueue(label: "following-backup.writes", qos: .utility)

    init(directory: URL? = nil) {
        self.directory = directory
    }

    // MARK: - Persistence

    func loadSnapshots(forAccountKey key: String) {
        writes.sync {} // a save on its way is part of the file
        loadedAccountKey = key
        snapshots = []
        fileIsReady = true
        guard let url = fileURL(forAccountKey: key) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return // a first start
        } catch {
            // Locked or briefly unreadable, not damaged: it stays, and is read
            // again before the next save.
            fileIsReady = false
            RelayProcessManager.shared.addLog("Follow list copies can't be read right now, so none are saved: \(error.localizedDescription)", level: "ERROR")
            return
        }
        do {
            snapshots = try JSONDecoder().decode(FollowingSnapshotStore.self, from: data).snapshots
        } catch {
            setAside(url, because: error)
        }
    }

    /// Moves a damaged file out of the way of the next save, to
    /// `following_snapshots_<key>.unreadable-<unix time>.json` beside it. The
    /// name keeps the key, so deleting the account deletes it too.
    private func setAside(_ url: URL, because damage: Error) {
        let stem = url.deletingPathExtension().lastPathComponent + ".unreadable-\(Int(Date().timeIntervalSince1970))"
        let folder = url.deletingLastPathComponent()
        var aside = folder.appendingPathComponent("\(stem).json")
        var n = 2
        while FileManager.default.fileExists(atPath: aside.path) {
            aside = folder.appendingPathComponent("\(stem)-\(n).json")
            n += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: aside) // never replaces a file
            RelayProcessManager.shared.addLog("Damaged follow list copies set aside as \(aside.lastPathComponent): \(damage.localizedDescription)", level: "ERROR")
        } catch {
            fileIsReady = false
            RelayProcessManager.shared.addLog("Damaged follow list copies can't be set aside, so none are saved: \(error.localizedDescription)", level: "ERROR")
        }
    }

    private func saveSnapshots(forAccountKey key: String) {
        guard fileIsReady, let url = fileURL(forAccountKey: key) else { return }
        let store = FollowingSnapshotStore(snapshots: snapshots)
        writes.async {
            if let data = try? JSONEncoder().encode(store) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// nil with no account ("" key): nothing is saved for nobody.
    private func fileURL(forAccountKey key: String) -> URL? {
        guard !key.isEmpty else { return nil }
        let name = "following_snapshots_\(key.replacingOccurrences(of: "/", with: "_")).json"
        if let directory { return directory.appendingPathComponent(name) }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil // no folder to keep them in
        }
        let havenDir = appSupport.appendingPathComponent("Haven", isDirectory: true)
        try? FileManager.default.createDirectory(at: havenDir, withIntermediateDirectories: true)
        return havenDir.appendingPathComponent(name)
    }

    /// Factory reset: the backups in memory go with their files.
    func forgetAll() {
        snapshots = []
        loadedAccountKey = ""
    }

    // MARK: - Snapshot Management

    /// Called after contact list loads from relays. Creates a new snapshot only if the
    /// pubkey set differs from the most recent snapshot. Skips empty lists.
    func maybeCreateSnapshot(
        pubkeys: [String],
        pTags: [[String]],
        contactListContent: String,
        contactListCreatedAt: Int64? = nil,
        forAccountKey key: String
    ) {
        // Never snapshot an empty contact list
        guard !pubkeys.isEmpty else { return }

        // Ensure we're loaded for the right account, from a file that was read
        loadIfNeeded(forAccountKey: key)
        guard fileIsReady else { return }

        // Check if the pubkey set differs from the most recent snapshot
        if let latest = snapshots.last {
            let currentSet = Set(pubkeys)
            let latestSet = Set(latest.pubkeys)
            if currentSet == latestSet {
                // Same follow set — don't add a duplicate, but adopt a newer
                // created_at so the local-edit guard reflects the latest publish.
                if let ts = contactListCreatedAt,
                   ts > (latest.contactListCreatedAt ?? 0) {
                    var updated = latest
                    updated.contactListCreatedAt = ts
                    snapshots[snapshots.count - 1] = updated
                    saveSnapshots(forAccountKey: key)
                }
                return
            }
        }

        let snapshot = FollowingSnapshot(
            id: UUID(),
            capturedAt: Date(),
            pubkeys: pubkeys,
            pTags: pTags,
            contactListContent: contactListContent,
            contactListCreatedAt: contactListCreatedAt
        )
        snapshots.append(snapshot)

        // Prune oldest beyond the limit
        if snapshots.count > FollowingSnapshotStore.maxSnapshots {
            let excess = snapshots.count - FollowingSnapshotStore.maxSnapshots
            snapshots.removeFirst(excess)
        }

        saveSnapshots(forAccountKey: key)
    }

    /// The `created_at` of the most recent durable snapshot for an account, or 0
    /// if none. Used to prime the contact-list overwrite guard so an older relay
    /// copy can't clobber a newer local edit — even after the feed snapshot TTL.
    func latestContactListCreatedAt(forAccountKey key: String) -> Int64 {
        loadIfNeeded(forAccountKey: key)
        return snapshots.last?.contactListCreatedAt ?? 0
    }

    /// The follow set of an account's most recent backup, [] if none.
    func latestPubkeys(forAccountKey key: String) -> [String] {
        loadIfNeeded(forAccountKey: key)
        return snapshots.last?.pubkeys ?? []
    }

    /// An account's copies, oldest first; [] while another account's are loaded.
    func copies(forAccountKey key: String) -> [FollowingSnapshot] {
        loadedAccountKey == key ? snapshots : []
    }

    /// Also reads again a file that could not be read last time.
    func loadIfNeeded(forAccountKey key: String) {
        if loadedAccountKey != key || !fileIsReady { loadSnapshots(forAccountKey: key) }
    }

    func deleteSnapshot(id: UUID, forAccountKey key: String) {
        // Never save one account's copies into another's file.
        loadIfNeeded(forAccountKey: key)
        snapshots.removeAll { $0.id == id }
        saveSnapshots(forAccountKey: key)
    }
}
