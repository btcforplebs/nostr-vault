import XCTest
@testable import MediaLogic

/// Meshign thread e5c1199a step 3: a sign request iOS let Meshign miss is
/// asked again for a few minutes, quietly, until it lands; Cancel stops it
/// and drops a late answer; the same event is never handed out twice.
@MainActor
final class SignerRetryTests: XCTestCase {
    private struct NoAnswer: Error, Equatable {}
    private struct Refused: Error, Equatable {}
    private struct Cancelled: Error, Equatable {}
    private struct WindowOver: Error, Equatable {}

    private func run(_ retry: SignerRetry,
                     tryDeadline: Double = 0.1,
                     window: Double = 3,
                     delay: Double = 0.05,
                     onRetrying: @escaping @MainActor () -> Void = {},
                     onLateAnswer: @escaping @MainActor () -> Void = {},
                     attempt: @escaping @MainActor (Int, @escaping @MainActor () -> Bool) async throws -> String) async throws -> String {
        try await retry.run(tryDeadline: tryDeadline, window: window, delay: { _ in delay },
                            cancelledError: Cancelled(), windowError: { _ in WindowOver() },
                            isRetryable: { $0 is NoAnswer },
                            onRetrying: onRetrying, onLateAnswer: onLateAnswer, attempt: attempt)
    }

    func testBackoffGrowsThenHolds() {
        XCTAssertEqual(SignerRetryPlan.windowSeconds, 300)
        XCTAssertEqual((1...7).map { SignerRetryPlan.delay(afterTry: $0) }, [5, 10, 20, 40, 60, 60, 60])
        XCTAssertTrue(SignerRetryPlan.mayTryAgain(elapsed: 200))
        XCTAssertFalse(SignerRetryPlan.mayTryAgain(elapsed: 299.5))
    }

    func testFirstAnswerNeedsNoRetry() async throws {
        let retry = SignerRetry()
        var retried = false
        let answer = try await run(retry, onRetrying: { retried = true }) { _, _ in "signed" }
        XCTAssertEqual(answer, "signed")
        XCTAssertEqual(retry.tries, 1)
        XCTAssertFalse(retried)
        XCTAssertFalse(retry.retrying)
    }

    /// The signer misses two requests (closed waits) and answers the third.
    func testMissedRequestsAreAskedAgainUntilOneLands() async throws {
        let retry = SignerRetry()
        var retried = 0
        let answer = try await run(retry, onRetrying: { retried += 1 }) { n, _ in
            if n < 3 { throw NoAnswer() }
            return "signed on try \(n)"
        }
        XCTAssertEqual(answer, "signed on try 3")
        XCTAssertEqual(retry.tries, 3)
        XCTAssertEqual(retried, 1, "told once that it is still trying")
        XCTAssertTrue(retry.retrying)
    }

    /// Try 1 sits past its deadline, try 2 starts; try 1 answers late and wins.
    /// Try 2's answer that follows is dropped: one signed event, once.
    func testLateAnswerFromAnEarlierTryWinsAndTheNextIsDropped() async throws {
        let retry = SignerRetry()
        var late = 0
        var stillWantedAtSend: [Int: Bool] = [:]
        let answer = try await run(retry, onLateAnswer: { late += 1 }) { n, stillWanted in
            if n == 1 {
                try await Task.sleep(nanoseconds: 250_000_000)
                return "try 1"
            }
            stillWantedAtSend[n] = stillWanted()
            try await Task.sleep(nanoseconds: 600_000_000)
            return "try \(n)"
        }
        XCTAssertEqual(answer, "try 1")
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(late, 1, "the second answer is dropped")
        XCTAssertEqual(retry.tries, 2, "never more than two requests waiting at once")
        XCTAssertEqual(stillWantedAtSend[2], true)
    }

    func testRefusalStopsAtOnce() async {
        let retry = SignerRetry()
        do {
            _ = try await run(retry) { _, _ in throw Refused() }
            XCTFail("a refusal is an answer")
        } catch {
            XCTAssertEqual(error as? Refused, Refused())
        }
        XCTAssertEqual(retry.tries, 1)
    }

    /// A manual-approval signer refuses try 1 after try 2 went out: that
    /// refusal ends it, no more prompts (Tron, #3948).
    func testRefusalOfAnEarlierTryStopsAtOnce() async {
        let retry = SignerRetry()
        let start = Date()
        do {
            _ = try await run(retry, tryDeadline: 0.1, window: 3, delay: 0.05) { n, _ in
                if n == 1 {
                    try await Task.sleep(nanoseconds: 300_000_000)
                    throw Refused()
                }
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return "never"
            }
            XCTFail("a refusal of an earlier try is an answer")
        } catch {
            XCTAssertEqual(error as? Refused, Refused())
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.8)
        let tries = retry.tries
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(retry.tries, tries, "no new try after the refusal")
    }

    func testCancelStopsAndDropsALateAnswer() async throws {
        let retry = SignerRetry()
        var late = 0
        var sentAfterCancel = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            retry.cancel()
        }
        let start = Date()
        do {
            _ = try await run(retry, onLateAnswer: { late += 1 }) { n, stillWanted in
                try await Task.sleep(nanoseconds: 50_000_000)
                if retry.cancelled && stillWanted() { sentAfterCancel = true }
                if n == 1 {
                    try await Task.sleep(nanoseconds: 600_000_000)
                    return "too late"
                }
                throw NoAnswer()
            }
            XCTFail("cancel must end it")
        } catch {
            XCTAssertEqual(error as? Cancelled, Cancelled())
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "cancel answers at once")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(late, 1, "the answer after cancel is dropped")
        XCTAssertFalse(sentAfterCancel, "nothing is sent after cancel")
    }

    func testGivesUpWhenTheWindowEnds() async {
        let retry = SignerRetry()
        let start = Date()
        do {
            _ = try await run(retry, window: 1.5) { _, _ in throw NoAnswer() }
            XCTFail()
        } catch {
            XCTAssertEqual(error as? WindowOver, WindowOver())
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
        XCTAssertGreaterThan(retry.tries, 2)
    }

    /// Coming back to the app tries again now, not after the backoff.
    func testNudgeSkipsTheBackoff() async throws {
        let retry = SignerRetry()
        let start = Date()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            retry.nudge()
        }
        let answer = try await run(retry, window: 60, delay: 30) { n, _ in
            if n == 1 { throw NoAnswer() }
            return "signed"
        }
        XCTAssertEqual(answer, "signed")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testCancelBeforeRunNeverSends() async {
        let retry = SignerRetry()
        retry.cancel()
        var sent = false
        do {
            _ = try await run(retry) { _, stillWanted in
                if stillWanted() { sent = true }
                return "x"
            }
            XCTFail()
        } catch {
            XCTAssertEqual(error as? Cancelled, Cancelled())
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(sent)
    }
}

/// Wiring, read from the app's sources (the app has no test bundle).
final class SignerRetryWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testWiring() throws {
        let methods = try source("HavenApp/Services/NIP46/NIP46Service+Methods.swift")
        XCTAssertTrue(methods.contains("cancelledError: NIP46Error.cancelled,"))
        XCTAssertTrue(methods.contains("isRetryable: { NIP46Error.meansNoAnswer($0) },"))
        let errors = try source("HavenApp/Services/NIP46/NIP46Error.swift")
        XCTAssertTrue(errors.contains("case .timeout, .noAnswer, .offline, .notConnected: return true"),
                      "only no-answer errors are asked again; a refusal is an answer")
        let retry = try source("HavenApp/Services/NIP46/NIP46Service+Retry.swift")
        XCTAssertTrue(retry.contains("UIApplication.didBecomeActiveNotification"))
        XCTAssertTrue(retry.contains("NIP46Service.shared.nudgeSignerRetries()"))
        let pill = try source("HavenApp/Views/Components/Pills/PillLaneStack.swift")
        XCTAssertTrue(pill.contains("PillButton(\"Cancel\") { signer.cancelSignerRetries() }"))
        let chrome = try source("HavenApp/Views/Compose/ComposeView+Chrome.swift")
        XCTAssertTrue(chrome.contains("} else if isPosting && signer.isRetryingSign {"))
        XCTAssertTrue(chrome.contains("Button(\"Cancel\") { signer.cancelSignerRetries() }"))
    }
}
