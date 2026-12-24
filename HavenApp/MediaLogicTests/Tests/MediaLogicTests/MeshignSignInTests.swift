import XCTest
@testable import MediaLogic

/// Only Meshign's own answer finishes a sign-in; any other leaves it waiting.
@MainActor
final class MeshignSignInTests: XCTestCase {
    private let signIn = MeshignSignIn.shared
    private let meshign = "dev.nostr.ClaveFIPS"

    private func answer(_ signer: String) -> URL {
        let link = "bunker://\(String(repeating: signer, count: 32))"
            + "?fips=npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut&fips_port=4846&secret=s1"
        return URL(string: "nostrvault://signer?link=\(MeshignSignInLink.strict(link))")!
    }

    override func setUp() async throws { await MeshignSignIn.shared.cancel() }
    override func tearDown() async throws { await MeshignSignIn.shared.cancel() }

    func testMeshignsAnswerIsTaken() {
        XCTAssertNotNil(signIn.start())
        XCTAssertTrue(signIn.handle(answer("ab"), from: meshign))
        XCTAssertEqual(signIn.answer?.link.contains(String(repeating: "ab", count: 32)), true)
        XCTAssertNil(signIn.pending)
    }

    func testAnotherOpenersAnswerLeavesTheSignInWaiting() {
        XCTAssertNotNil(signIn.start())
        for opener in [nil, "", "com.example.other", "dev.nostr.ClaveFIPS.ClaveNSE"] {
            XCTAssertTrue(signIn.handle(answer("ee"), from: opener), "never passed on to the link router")
            XCTAssertNil(signIn.answer, opener ?? "nil")
            XCTAssertNotNil(signIn.pending, opener ?? "nil")
        }
        XCTAssertTrue(signIn.handle(answer("ab"), from: meshign))
        XCTAssertEqual(signIn.answer?.link.contains(String(repeating: "ab", count: 32)), true)
    }

    func testNothingIsTakenWithNoSignInWaiting() {
        XCTAssertTrue(signIn.handle(answer("ab"), from: meshign))
        XCTAssertNil(signIn.answer)
    }

    func testOtherLinksAreNotHandled() {
        XCTAssertFalse(signIn.handle(URL(string: "nostrvault://feed")!, from: meshign))
        XCTAssertFalse(signIn.handle(URL(string: "nostrvault://feed")!, from: nil))
    }
}
