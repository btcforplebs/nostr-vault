import Foundation

/// How long someone waits on a remote signer for a thing they did (a post, a
/// reaction, a follow) before the app says the signer didn't answer.
///
/// The bunker bridge gives each step its own timeout: a log-in can take 60 s
/// for `connect` and 30 s for `get_public_key`, then `sign_event` waits 90 s.
/// Stacked, a signer that never answered kept a post on "Waiting for your
/// signer…" for about four minutes before it failed (meshign#33). The person
/// now hears back after `userActionSeconds` (relay link) or
/// `fipsUserActionSeconds` (FIPS link), whatever step is stuck, and can try
/// again. The bridge call is not cut short: it ends on its own timeout,
/// and its answer is dropped, so the session checks that run when it ends
/// (`recheckSession`) still happen.
///
/// Since Meshign e5c1199a step 3 this is the time one try gets: a try with
/// no answer is asked again for a few minutes (`SignerRetry`) before the
/// person is told it failed.
enum SignerAnswerDeadline {
    static let userActionSeconds: Double = 30
    /// A FIPS signer may be a locked phone that has to be woken first: that
    /// takes about 40 s (15–32 s measured for Meshign), and it still signs.
    /// Cut at 30 s, its answer was thrown away and Try Again woke it again,
    /// so a phone that is always that slow could never post (Tron, #3940).
    static let fipsUserActionSeconds: Double = 60

    /// The deadline for a thing the person did, by the signer's link.
    static func userActionSeconds(bunkerLink: String) -> Double {
        BunkerURI.namesFips(bunkerLink) ? fipsUserActionSeconds : userActionSeconds
    }

    /// Runs `work` and returns its answer, or throws `timeoutError` once
    /// `seconds` pass without one. `onDeadline` runs (once) when the time runs
    /// out first; a late answer from `work` is then thrown away.
    static func race<T>(seconds: Double,
                        timeoutError: Error,
                        onDeadline: @escaping @MainActor () -> Void = {},
                        _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let once = AnswerOnce<T>()
        return try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            let timer = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                if once.finish(.failure(timeoutError)) { onDeadline() }
            }
            Task { @MainActor in
                let result: Result<T, Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                if once.finish(result) { timer.cancel() }
            }
        }
    }
}

/// Resumes a continuation exactly once, from whichever side gets there first.
private final class AnswerOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock(); defer { lock.unlock() }
        self.continuation = continuation
    }

    /// True when this call was the one that answered.
    func finish(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        guard let continuation else { return false }
        continuation.resume(with: result)
        return true
    }
}
