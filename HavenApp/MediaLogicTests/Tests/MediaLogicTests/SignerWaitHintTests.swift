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
        let gate = try XCTUnwrap(body.range(of: "if userAction {\n            userRequestsWaiting += 1"))
        let sleep = try XCTUnwrap(body.range(of: "try? await Task.sleep(nanoseconds: Self.signerWaitHintDelay)"))
        let show = try XCTUnwrap(body.range(of: "self?.waitingForSigner = true"))
        let call = try XCTUnwrap(body.range(of: "let answer = try await body()"))
        XCTAssertLessThan(gate.lowerBound, sleep.lowerBound)
        XCTAssertLessThan(sleep.lowerBound, show.lowerBound)
        XCTAssertLessThan(show.lowerBound, call.lowerBound)
        // Cleared in a defer once no user request is left, cancelled if it answered first.
        XCTAssertTrue(body.contains("hintTask?.cancel()"))
        XCTAssertTrue(body.contains("if userRequestsWaiting == 0 { waitingForSigner = false }"))
    }

    func testPillIsInBothLanes() throws {
        XCTAssertTrue(try source("HavenApp/Views/Components/Pills/PillLaneStack.swift").contains("            SignerWaitPill()\n"))
        XCTAssertTrue(try source("HavenApp-iOS/SceneDelegate.swift").contains("            SignerWaitPill()\n"))
    }
}
