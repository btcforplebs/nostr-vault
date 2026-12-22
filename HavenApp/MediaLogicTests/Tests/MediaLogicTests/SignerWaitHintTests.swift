import XCTest

/// "Waiting for your signer…" (Logen 2026-12-08): shown only for something the
/// person did that the signer has left unanswered for 3 s, cleared when the
/// last such request ends, and drawn in both pill lanes (iPhone/iPad and Mac).
final class SignerWaitHintTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testHintWaitsThreeSecondsAndOnlyForUserActions() throws {
        let service = try source("HavenApp/Services/NIP46Service.swift")
        XCTAssertTrue(service.contains("static let signerWaitHintDelay: UInt64 = 3_000_000_000"))

        let bridge = try source("HavenApp/Services/NIP46/NIP46Service+Bridge.swift")
        let start = try XCTUnwrap(bridge.range(of: "func signerRequest<T>("))
        let body = String(bridge[start.upperBound...])
        let gate = try XCTUnwrap(body.range(of: "userAction && showsWait ? beginUserWait() : nil"))
        let call = try XCTUnwrap(body.range(of: "let answer = try await body()"))
        XCTAssertLessThan(gate.lowerBound, call.lowerBound)
        let begin = try XCTUnwrap(bridge.range(of: "func beginUserWait() -> Task<Void, Never> {"))
        let helpers = String(bridge[begin.lowerBound...])
        let count = try XCTUnwrap(helpers.range(of: "userRequestsWaiting += 1"))
        let sleep = try XCTUnwrap(helpers.range(of: "try? await Task.sleep(nanoseconds: Self.signerWaitHintDelay)"))
        let show = try XCTUnwrap(helpers.range(of: "self?.waitingForSigner = true"))
        XCTAssertLessThan(count.lowerBound, sleep.lowerBound)
        XCTAssertLessThan(sleep.lowerBound, show.lowerBound)
        // Cleared once no user request is left, cancelled if it answered first.
        XCTAssertTrue(helpers.contains("hint.cancel()"))
        XCTAssertTrue(helpers.contains("if userRequestsWaiting == 0 { waitingForSigner = false }"))
        // A post shows the wait from before its log-in, and ends it at the deadline.
        let methods = try source("HavenApp/Services/NIP46/NIP46Service+Methods.swift")
        XCTAssertTrue(methods.contains("let hint = beginUserWait()\n        beginSignerRetry(retry)\n        defer {\n            endSignerRetry(retry)\n            endUserWait(hint)\n        }"))
    }

    func testPillIsInBothLanes() throws {
        XCTAssertTrue(try source("HavenApp/Views/Components/Pills/PillLaneStack.swift").contains("            SignerWaitPill()\n"))
        XCTAssertTrue(try source("HavenApp-iOS/SceneDelegate.swift").contains("            SignerWaitPill()\n"))
    }
}
