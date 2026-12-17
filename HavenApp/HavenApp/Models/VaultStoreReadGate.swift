import Foundation

/// At most `limit` store reads (QueryVaultC) at a time. An account switch
/// (a tapped notification for another account) starts six or seven reads per
/// other account at once, each holding its whole answer in the engine and in
/// the app; the gate keeps that burst to a few answers in memory at a time.
/// Reads past the limit wait their turn, first come first served.
actor VaultStoreReadGate {
    static let shared = VaultStoreReadGate(limit: 3)

    nonisolated let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// Takes a slot, waiting while all are taken.
    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Gives the slot back, or hands it straight to the next waiting read.
    func release() {
        if waiting.isEmpty {
            running = max(0, running - 1)
        } else {
            waiting.removeFirst().resume()
        }
    }

    /// Runs `body` inside a slot.
    func run<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T {
        await acquire()
        let value = await body()
        release()
        return value
    }

    /// Runs `body` inside a slot, unless the calling task was cancelled
    /// while it waited (an account switch replaced by a newer one): then the
    /// slot goes straight back and the answer is nil.
    func runUnlessCancelled<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T? {
        await acquire()
        if Task.isCancelled {
            release()
            return nil
        }
        let value = await body()
        release()
        return value
    }
}
