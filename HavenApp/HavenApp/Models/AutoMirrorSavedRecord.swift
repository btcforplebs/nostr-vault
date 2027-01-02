import Foundation

/// The files Auto-Mirror itself saved into this vault, by hash, so turning
/// Auto-Mirror off can offer to remove them from the phone (Logen,
/// 2027-01-02). Only a run Auto-Mirror started on its own records (not the
/// dashboard's Import media), and only a file that run stored new: one that
/// was already here is not its file. Any other save of the same file (an
/// upload, Save to Vault, a paste) takes it off, so a file the user saved
/// on purpose is never offered. Files saved before this record existed can't
/// be told apart (`AutoMirrorLedger` also lists files that were already
/// here), so they are never offered: `since` is when recording started.
/// Lives in the vault's data folder next to `AutoMirrorLedger`.
struct AutoMirrorSavedRecord: Codable, Equatable {
    static let fileName = "automirror_stored.json"

    /// When this device started recording.
    let since: Date
    private(set) var hashes: Set<String> = []

    init(since: Date, hashes: Set<String> = []) {
        self.since = since
        self.hashes = Set(hashes.map { $0.lowercased() }.filter(AutoMirrorLedger.isHash))
    }

    mutating func add(_ sha256: String) {
        let hash = sha256.lowercased()
        if AutoMirrorLedger.isHash(hash) { hashes.insert(hash) }
    }

    mutating func forget(_ sha256: String) {
        hashes.remove(sha256.lowercased())
    }

    /// The recorded files still in the vault folder (names `<hash>` or
    /// `<hash>.<ext>`), sorted. What turning Auto-Mirror off may offer.
    func removable(vaultFileNames: [String]) -> [String] {
        let here = Set(vaultFileNames.compactMap { name -> String? in
            let base = name.lowercased().split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
            return AutoMirrorLedger.isHash(base) ? base : nil
        })
        return hashes.intersection(here).sorted()
    }
}

/// Reads and writes `AutoMirrorSavedRecord` in the relay data folder, from
/// any thread. A record that can't be read starts over empty from now: its
/// files are then kept, never guessed at.
final class AutoMirrorSavedStore: @unchecked Sendable {
    static let shared = AutoMirrorSavedStore()

    /// true inside a run Auto-Mirror started on its own (`MirrorService`):
    /// its new files are recorded, and its saves don't take any off.
    @TaskLocal static var automaticRun = false

    private let lock = NSLock()
    private let now: () -> Date
    /// Saved by hand since this app started: an automatic run that ends
    /// later never records these, even when its group downloaded the file
    /// before the hand save (Tron, #4553 must-fix 1). An automatic run only
    /// stores files not already here, so a hand save before it needs no entry.
    private var savedByHand = Set<String>()

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    static func fileURL(relayDataDir: URL) -> URL {
        relayDataDir.appendingPathComponent(AutoMirrorSavedRecord.fileName)
    }

    /// The record, started (and written) on first use.
    func record(relayDataDir: URL) -> AutoMirrorSavedRecord {
        lock.withLock { loadLocked(relayDataDir) }
    }

    /// Adds the files an automatic run stored new.
    func add(_ hashes: [String], relayDataDir: URL) {
        guard !hashes.isEmpty else { return }
        lock.withLock {
            var record = loadLocked(relayDataDir)
            hashes.filter { !savedByHand.contains($0.lowercased()) }.forEach { record.add($0) }
            saveLocked(record, relayDataDir)
        }
    }

    /// A file saved by hand (upload, Save to Vault, paste, backup restore):
    /// off the record, and kept off by a run still going.
    func savedByHand(_ hashes: [String], relayDataDir: URL) {
        lock.withLock { hashes.forEach { savedByHand.insert($0.lowercased()) } }
        forget(hashes, relayDataDir: relayDataDir)
    }

    /// Whether `sha256` is still Auto-Mirror's: read again from the file.
    func contains(_ sha256: String, relayDataDir: URL) -> Bool {
        record(relayDataDir: relayDataDir).hashes.contains(sha256.lowercased())
    }

    /// Takes files off: saved some other way, or removed from this device.
    func forget(_ hashes: [String], relayDataDir: URL) {
        lock.withLock {
            var record = loadLocked(relayDataDir)
            let before = record
            hashes.forEach { record.forget($0) }
            // Not written: drop the whole record rather than keep offering a
            // file saved on purpose.
            if record != before, !saveLocked(record, relayDataDir) {
                try? FileManager.default.removeItem(at: Self.fileURL(relayDataDir: relayDataDir))
            }
        }
    }

    private func loadLocked(_ dir: URL) -> AutoMirrorSavedRecord {
        let url = Self.fileURL(relayDataDir: dir)
        if let data = try? Data(contentsOf: url),
           let record = try? JSONDecoder().decode(AutoMirrorSavedRecord.self, from: data) {
            return record
        }
        let fresh = AutoMirrorSavedRecord(since: now())
        saveLocked(fresh, dir)
        return fresh
    }

    @discardableResult
    private func saveLocked(_ record: AutoMirrorSavedRecord, _ dir: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        return (try? data.write(to: Self.fileURL(relayDataDir: dir), options: .atomic)) != nil
    }
}
