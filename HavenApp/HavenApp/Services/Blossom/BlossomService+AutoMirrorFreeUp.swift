import Foundation

/// Turning Auto-Mirror off on an iPhone or iPad offers to free the space its
/// files take (Logen, 2027-01-02). Only files Auto-Mirror saved on its own
/// (`AutoMirrorSavedRecord`), and each one goes through `deleteHere`: it is
/// removed only when another place proves, right now, that it holds the same
/// file. Nothing is ever deleted from a server or another device. The Mac
/// keeps its files. Android twin: Tom's build of the same prompt.
extension BlossomService {
    /// A save made any other way than an automatic Auto-Mirror run: the file
    /// is no longer Auto-Mirror's to offer.
    func forgetAutoMirrorSavedUnlessAutomatic(_ sha256: String) async {
        #if os(iOS)
        guard !AutoMirrorSavedStore.automaticRun else { return }
        let dir = await MainActor.run { configService.relayDataDir }
        AutoMirrorSavedStore.shared.savedByHand([sha256], relayDataDir: dir)
        #endif
    }

    #if os(iOS)
    struct AutoMirrorFreeable: Equatable {
        var hashes: [String]
        var bytes: Int64
    }

    struct AutoMirrorFreed: Equatable {
        var removed = 0
        var bytes: Int64 = 0
        /// Left here: no other copy could be proven now, or the delete failed.
        var kept = 0
    }

    /// Auto-Mirror's files still on this device, and their size on disk.
    func autoMirrorFreeable() async -> AutoMirrorFreeable {
        let (dir, vault) = await MainActor.run {
            (configService.relayDataDir, configService.relayDataDir.appendingPathComponent(configService.config.blossomPath))
        }
        // A file a delete left aside when the app quit comes back first (Tron, #4553 must-fix 2).
        DeviceRemovedStore.shared.recoverSetAside(relayDataDir: dir, vault: vault)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: vault.path)) ?? []
        let hashes = AutoMirrorSavedStore.shared.record(relayDataDir: dir).removable(vaultFileNames: names)
        var bytes: Int64 = 0
        for hash in hashes { bytes += Self.vaultBytes(of: hash, in: vault) }
        return AutoMirrorFreeable(hashes: hashes, bytes: bytes)
    }

    /// Removes each of `hashes` from this device through `deleteHere`, one at
    /// a time. `progress(done, total)` after each.
    func freeAutoMirrored(_ hashes: [String], progress: @MainActor @escaping (Int, Int) -> Void) async -> AutoMirrorFreed {
        let (dir, vault) = await MainActor.run {
            (configService.relayDataDir, configService.relayDataDir.appendingPathComponent(configService.config.blossomPath))
        }
        var out = AutoMirrorFreed()
        for (i, hash) in hashes.enumerated() {
            let bytes = Self.vaultBytes(of: hash, in: vault)
            // Saved by hand since the prompt opened: off the record, so it stays.
            let stillAutoMirrors = { AutoMirrorSavedStore.shared.contains(hash, relayDataDir: dir) }
            guard stillAutoMirrors() else {
                out.kept += 1
                await progress(i + 1, hashes.count)
                continue
            }
            switch await deleteHere(sha256: hash, stillWanted: stillAutoMirrors) {
            case .deleted:
                out.removed += 1
                out.bytes += bytes
                AutoMirrorSavedStore.shared.forget([hash], relayDataDir: dir)
            case .refused(let why), .failed(let why):
                out.kept += 1
                logger.info("Auto-Mirror off: kept \(hash.prefix(8)) on this device: \(why)")
            }
            await progress(i + 1, hashes.count)
        }
        appLog("Auto-Mirror off: removed \(out.removed) file(s) (\(out.bytes) bytes) from this device, kept \(out.kept)")
        return out
    }

    /// Bytes on disk of every vault name of `hash` (`<hash>`, `<hash>.<ext>`).
    private static func vaultBytes(of hash: String, in vault: URL) -> Int64 {
        DeviceRemovedStore.vaultFiles(of: hash, in: vault).reduce(0) { sum, url in
            sum + ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }
    #endif
}
