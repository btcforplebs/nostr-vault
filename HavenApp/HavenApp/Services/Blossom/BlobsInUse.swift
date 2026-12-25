import Foundation

/// Which photos and videos something in the app is using, by hash: a note
/// being written, a share card, a post handed on to be sent, any upload to a
/// media server. The same picture picked twice is the same file on the
/// servers, so taking one upload back (`BlossomService.takeBack`) must not
/// delete what another note or card is using by then.
///
/// Each use has its own id. A note being written uses the attachment's, a
/// share card its own, and they release it when the photo is taken out or the
/// card is discarded. Whatever was posted or handed on is never released.
/// Lasts until the app closes; after that the check before an upload
/// (`serversLackingBlob`) finds the file on the servers.
final class BlobsInUse: @unchecked Sendable {
    static let shared = BlobsInUse()

    private let lock = NSLock()
    private var uses: [String: Set<UUID>] = [:]
    private var deleting: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    /// Marks the blob as used. Call it before asking a server for the blob or
    /// sending it one: a delete already on its way ends first, so what the
    /// server then says still holds.
    func claim(_ sha256: String, by use: UUID) async {
        while true {
            let done = lock.withLock { () -> Bool in
                guard !deleting.contains(sha256) else { return false }
                uses[sha256, default: []].insert(use)
                return true
            }
            if done { return }
            await deleteEnded(sha256)
        }
    }

    /// `use` is over: its photo was taken out, or its card discarded.
    func release(_ use: UUID) {
        lock.withLock {
            for sha256 in uses.keys {
                uses[sha256]?.remove(use)
                if uses[sha256]?.isEmpty == true { uses[sha256] = nil }
            }
        }
    }

    func isUsed(_ sha256: String) -> Bool { lock.withLock { uses[sha256] != nil } }

    /// Runs `delete` if nothing uses the blob, and holds back new uses until
    /// it has ended. nil when the blob is in use.
    func ifUnused<T>(_ sha256: String, _ delete: () async throws -> T) async rethrows -> T? {
        while true {
            let (used, mine) = lock.withLock { () -> (Bool, Bool) in
                if uses[sha256] != nil { return (true, false) }
                return (false, deleting.insert(sha256).inserted)
            }
            if used { return nil }
            if mine { break }
            await deleteEnded(sha256)
        }
        defer {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                deleting.remove(sha256)
                return waiting.removeValue(forKey: sha256) ?? []
            }
            waiters.forEach { $0.resume() }
        }
        return try await delete()
    }

    private func deleteEnded(_ sha256: String) async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                guard deleting.contains(sha256) else { return true }
                waiting[sha256, default: []].append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}
