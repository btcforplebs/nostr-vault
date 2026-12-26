import Foundation

/// Runs jobs side by side and hands back the first one that succeeds, without
/// waiting for the others. The rest keep running to the end on their own
/// (unstructured tasks), so a post goes out as soon as one Blossom server has
/// the file while the other servers still get their copy. A server that hangs
/// can no longer hold the post: before, the upload pass waited for every
/// server and posted the first in list order.
///
/// Cancelling the caller cancels every job. The slower ones outlive the call,
/// so `running` is how to stop those afterwards (`RunningUploads`).
enum FirstAnswer {
    /// The first non-nil result, or nil once every job has finished with nil.
    /// `onLate` sees each result that arrives after the winner (for logging).
    /// `onAllDone` runs once every job has finished, winner or not (to
    /// delete a file the stragglers were still reading).
    static func first<T: Sendable>(
        _ jobs: [@Sendable () async -> T?],
        running: JobGroup = JobGroup(),
        onLate: (@Sendable (Int, T?) -> Void)? = nil,
        onAllDone: (@Sendable () -> Void)? = nil
    ) async -> T? {
        guard !jobs.isEmpty else { onAllDone?(); running.finish(); return nil }
        let state = Race<T>(count: jobs.count, onLate: onLate, onAllDone: { onAllDone?(); running.finish() })
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { await state.start(continuation) }
                for (index, job) in jobs.enumerated() {
                    running.add(Task {
                        let result = await job()
                        await state.finished(index, result)
                    })
                }
            }
        } onCancel: { running.cancel() }
    }

    /// The jobs of one race: stop them all, and wait until none is running.
    final class JobGroup: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [Task<Void, Never>] = []
        private var cancelled = false
        private var over = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        fileprivate func add(_ task: Task<Void, Never>) {
            let stop = lock.withLock { () -> Bool in tasks.append(task); return cancelled }
            if stop { task.cancel() }
        }

        func cancel() {
            let all = lock.withLock { () -> [Task<Void, Never>] in cancelled = true; return tasks }
            all.forEach { $0.cancel() }
        }

        func finish() {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                over = true
                defer { waiting = [] }
                return waiting
            }
            waiters.forEach { $0.resume() }
        }

        /// Returns once every job has ended.
        func ended() async {
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Bool in
                    if !over { waiting.append(continuation) }
                    return over
                }
                if now { continuation.resume() }
            }
        }
    }

    private actor Race<T: Sendable> {
        private var remaining: Int
        private var continuation: CheckedContinuation<T?, Never>?
        private var early: [(Int, T?)] = []
        private var answered = false
        private let onLate: (@Sendable (Int, T?) -> Void)?
        private let onAllDone: (@Sendable () -> Void)?

        init(count: Int, onLate: (@Sendable (Int, T?) -> Void)?, onAllDone: (@Sendable () -> Void)?) {
            remaining = count
            self.onLate = onLate
            self.onAllDone = onAllDone
        }

        func start(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
            let pending = early
            early = []
            for (index, result) in pending { settle(index, result) }
        }

        func finished(_ index: Int, _ result: T?) {
            // A job can finish before `start` has stored the continuation.
            guard continuation != nil || answered else {
                early.append((index, result))
                return
            }
            settle(index, result)
        }

        private func settle(_ index: Int, _ result: T?) {
            remaining -= 1
            if answered {
                onLate?(index, result)
            } else if result != nil || remaining == 0 {
                answered = true
                continuation?.resume(returning: result)
                continuation = nil
            }
            if remaining == 0 { onAllDone?() }
        }
    }
}

/// The uploads to outside servers still going, by blob. The first server's
/// answer ends an upload for the note, not for the slower servers, and a
/// delete that overtakes one of those finds nothing there yet: the file lands
/// afterwards and stays public.
final class RunningUploads: @unchecked Sendable {
    static let shared = RunningUploads()

    private let lock = NSLock()
    private var groups: [String: [UUID: FirstAnswer.JobGroup]] = [:]

    /// Runs `upload` with a job group that `stop` can reach until its last job ends.
    func track<T>(_ sha256: String, _ upload: (FirstAnswer.JobGroup) async -> T) async -> T {
        let id = UUID(), group = FirstAnswer.JobGroup()
        lock.withLock { groups[sha256, default: [:]][id] = group }
        Task {
            await group.ended()
            lock.withLock {
                groups[sha256]?[id] = nil
                if groups[sha256]?.isEmpty == true { groups[sha256] = nil }
            }
        }
        return await upload(group)
    }

    /// Stops every upload of this blob and waits until none is still sending.
    func stop(_ sha256: String) async {
        let going = lock.withLock { Array((groups[sha256] ?? [:]).values) }
        going.forEach { $0.cancel() }
        for group in going { await group.ended() }
    }
}
