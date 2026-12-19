import Foundation

/// When a sign request the person made gets no answer, keep asking for a few
/// minutes instead of giving up at the first deadline (Meshign thread e5c1199a,
/// step 3).
///
/// iOS closes Meshign's waits when it sleeps, so a request sent then is never
/// seen. It is seen once iOS reopens a wait or the phone is used. Each try
/// still has the `SignerAnswerDeadline` time; after a try with no answer the
/// next one waits `delay(afterTry:)` and the whole thing stops after
/// `windowSeconds`. The person sees that it is still trying and can cancel.
///
/// One answer only: every try signs the same event, and the first signed
/// answer (from any try, even an earlier one that answers late) is the one
/// handed back. After that, or after Cancel, every other answer is dropped,
/// so the same event is never handed out twice.
enum SignerRetryPlan {
    /// How long to keep trying, from the first request.
    static let windowSeconds: Double = 300
    /// The wait before each new try, by tries made so far; the last repeats.
    static let backoffSeconds: [Double] = [5, 10, 20, 40, 60]
    /// At most this many tries may still be waiting on the signer at once.
    static let maxTriesInFlight = 2

    static func delay(afterTry tries: Int) -> Double {
        guard tries > 0 else { return 0 }
        return backoffSeconds[min(tries, backoffSeconds.count) - 1]
    }

    /// Whether another try may start `elapsed` seconds in: it must have
    /// time for at least a short answer before the window ends.
    static func mayTryAgain(elapsed: Double, window: Double = windowSeconds) -> Bool {
        elapsed + 1 < window
    }
}

/// One sign the person asked for, being retried. Shown by the pill and the
/// composer while `retrying`; `cancel()` stops it.
@MainActor
final class SignerRetry: ObservableObject, Identifiable {
    let id = UUID()
    let started = Date()
    /// Tries sent so far.
    @Published private(set) var tries = 0
    /// True once the first try got no answer: the person is told it is
    /// still trying.
    @Published private(set) var retrying = false
    private(set) var cancelled = false
    /// Set by `nudge`, cleared when the next try starts.
    private var nudged = false
    private var onCancel: (() -> Void)?
    private var wake: (() -> Void)?

    init() {}

    /// Stop trying. Whatever the signer answers from now on is dropped.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        onCancel?()
        onCancel = nil
    }

    /// Try now instead of waiting out the backoff (the app came back to the
    /// front, or the network came back).
    func nudge() {
        nudged = true
        wake?()
    }

    /// Runs `attempt` until one try answers, the signer refuses, the window
    /// ends or the person cancels.
    ///
    /// - `tryDeadline`: seconds one try gets before the next is planned.
    /// - `isRetryable`: errors that mean "no answer" (timeout, offline); any
    ///   other error (a refusal) ends it at once.
    /// - `attempt(tryNumber, stillWanted)`: one request to the signer. Check
    ///   `stillWanted()` right before sending: false once a newer try, an
    ///   answer or Cancel took over, so nothing goes out for nothing.
    /// - `onRetrying`: runs once, when the first try got no answer.
    /// - `onLateAnswer`: an answer that came after the result was settled
    ///   (a second answer, or any answer after Cancel), dropped.
    func run<T>(tryDeadline: Double,
                window: Double = SignerRetryPlan.windowSeconds,
                delay: @escaping (Int) -> Double = SignerRetryPlan.delay(afterTry:),
                cancelledError: Error,
                windowError: @escaping (Error?) -> Error,
                isRetryable: @escaping (Error) -> Bool,
                onRetrying: @escaping @MainActor () -> Void = {},
                onLateAnswer: @escaping @MainActor () -> Void = {},
                attempt: @escaping @MainActor (_ tryNumber: Int, _ stillWanted: @escaping @MainActor () -> Bool) async throws -> T) async throws -> T {
        let run = RetryRun<T>()
        wake = { [weak run] in run?.poke() }
        onCancel = { [weak run] in _ = run?.settle(.failure(cancelledError)) }
        if cancelled { _ = run.settle(.failure(cancelledError)) }
        defer { wake = nil; onCancel = nil }

        var lastError: Error?
        while run.outcome == nil {
            let number = tries + 1
            tries = number
            nudged = false
            run.current = number
            run.currentFailure = nil
            run.inFlight += 1
            Task { @MainActor in
                let result: Result<T, Error>
                do {
                    result = .success(try await attempt(number) { run.outcome == nil && run.current == number })
                } catch { result = .failure(error) }
                run.inFlight -= 1
                switch result {
                case .success:
                    // The first answer from any try, even one past its deadline.
                    if !run.settle(result) { onLateAnswer() }
                case .failure(let error):
                    // A refusal from any try, even an older one, is the
                    // person's answer: stop at once instead of asking again
                    // (Tron, #3948). A "no answer" only counts for the newest try.
                    if !isRetryable(error) {
                        _ = run.settle(.failure(error))
                    } else if run.current == number {
                        run.currentFailure = error
                    }
                }
                run.poke()
            }

            // This try's answer, failure or deadline.
            let tryEnd = Date().addingTimeInterval(tryDeadline)
            while run.outcome == nil, run.currentFailure == nil, Date() < tryEnd {
                await run.pause(until: tryEnd)
            }
            if run.outcome != nil { break }
            if let error = run.currentFailure {
                if !isRetryable(error) { _ = run.settle(.failure(error)); break }
                lastError = error
            }

            if !retrying { retrying = true; onRetrying() }
            let elapsed = Date().timeIntervalSince(started)
            let resumeAt = Date().addingTimeInterval(min(delay(number), max(0, window - elapsed)))
            while run.outcome == nil, !nudged, Date() < resumeAt {
                await run.pause(until: resumeAt)
            }
            if run.outcome != nil { break }
            guard SignerRetryPlan.mayTryAgain(elapsed: Date().timeIntervalSince(started), window: window) else {
                _ = run.settle(.failure(windowError(lastError)))
                break
            }
            // Never more than `maxTriesInFlight` requests waiting on the signer.
            while run.outcome == nil, run.inFlight >= SignerRetryPlan.maxTriesInFlight {
                let limit = started.addingTimeInterval(window)
                if Date() >= limit { _ = run.settle(.failure(windowError(lastError))); break }
                await run.pause(until: limit)
            }
        }
        return try run.outcome!.get()
    }
}

/// The one result of a retried sign: the first `settle` wins. The retry loop
/// is its only waiter; `poke` wakes it whenever something changed.
@MainActor
private final class RetryRun<T> {
    private(set) var outcome: Result<T, Error>?
    var current = 0
    var currentFailure: Error?
    var inFlight = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var generation = 0

    /// True when this call settled it.
    func settle(_ result: Result<T, Error>) -> Bool {
        guard outcome == nil else { return false }
        outcome = result
        poke()
        return true
    }

    func poke() {
        let w = waiter
        waiter = nil
        w?.resume()
    }

    /// Waits until poked or `date`.
    func pause(until date: Date) async {
        let seconds = date.timeIntervalSinceNow
        guard seconds > 0 else { return }
        generation += 1
        let mine = generation
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiter = c
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard let self, self.generation == mine else { return }
                self.poke()
            }
        }
    }
}
