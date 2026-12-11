import XCTest
@testable import MediaLogic

/// The done-only catch-up stamp the Cashu new-wallet gate reads (Tron's G1):
/// only a run that ended `done`, and whose start this app saw, stamps it.
final class MeshCopyV2CaughtUpTests: XCTestCase {
    private let peer = "npub1peer"
    private func line(_ s: String) throws -> MeshCopyV2.Progress { try XCTUnwrap(MeshCopyV2.parseLine(s)) }
    private var done: String { "COPY stage=done part=- bytes=0/0 items=5/5 source=mesh" }

    func testDoneCatchUpStampsStartAndEnd() throws {
        var r = MeshCopyV2.Record()
        r.copied[peer] = 10
        r.finished(try line(done), peer: peer, now: 150, startedAt: 100)
        XCTAssertEqual(r.caughtUp?[peer], .init(from: 100, at: 150))
        XCTAssertEqual(r.copied[peer], 150)
    }

    func testFailedCatchUpStampsCopiedButNotCaughtUp() throws {
        var r = MeshCopyV2.Record()
        r.copied[peer] = 10
        r.finished(try line("COPY stage=failed part=notes bytes=0/0 items=0/1 source=mesh error=no_space"),
                   peer: peer, now: 150, startedAt: 100)
        XCTAssertEqual(r.copied[peer], 150) // waits syncEvery, as before
        XCTAssertNil(r.caughtUp?[peer])
    }

    func testAdoptAndUnseenStartNeverStamp() throws {
        var r = MeshCopyV2.Record()
        r.adopt([peer])
        XCTAssertEqual(r.copied[peer], 0)
        XCTAssertNil(r.caughtUp)
        r.finished(try line(done), peer: peer, now: 150) // start not seen (resumed copy)
        XCTAssertNil(r.caughtUp)
    }

    func testForgetDropsTheStamp() throws {
        var r = MeshCopyV2.Record()
        r.copied[peer] = 10
        r.finished(try line(done), peer: peer, now: 150, startedAt: 100)
        r.forget(peer)
        XCTAssertNil(r.caughtUp?[peer])
    }

    func testOlderSaveDecodesWithoutIt() throws {
        let old = #"{"copied":{"npub1peer":5}}"#
        let r = try JSONDecoder().decode(MeshCopyV2.Record.self, from: Data(old.utf8))
        XCTAssertNil(r.caughtUp)
        XCTAssertEqual(r.copied["npub1peer"], 5)
    }
}
