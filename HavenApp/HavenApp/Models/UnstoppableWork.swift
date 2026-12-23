import Foundation

/// Waits for work that can't be stopped once started (a signer login blocks
/// in Go for up to 90 s). Cancelling the waiting task ends the wait at once
/// with `CancellationError`; the work runs on, and `late` hears when it ends
/// so its result can be cleaned up instead of used.
@MainActor
enum UnstoppableWork {
    static func value<T>(of work: @escaping @MainActor () async throws -> T,
                         late: @escaping @MainActor () -> Void) async throws -> T {
        let wait = Wait<T>()
        Task {
            let result: Result<T, Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            if !wait.end(result) { late() }
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { wait.continuation = $0 }
        } onCancel: {
            Task { @MainActor in
                if wait.end(.failure(CancellationError())) { wait.endedByCancel = true }
            }
        }
        // Cancelled in the same moment it finished: still cancelled.
        if Task.isCancelled, !wait.endedByCancel {
            late()
            throw CancellationError()
        }
        return try result.get()
    }

    @MainActor
    private final class Wait<T> {
        var continuation: CheckedContinuation<Result<T, Error>, Never>?
        var endedByCancel = false

        /// False when the wait was already over.
        func end(_ result: Result<T, Error>) -> Bool {
            guard let waiting = continuation else { return false }
            continuation = nil
            waiting.resume(returning: result)
            return true
        }
    }
}
