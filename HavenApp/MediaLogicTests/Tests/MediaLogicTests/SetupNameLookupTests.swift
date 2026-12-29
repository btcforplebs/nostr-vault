import XCTest
@testable import MediaLogic

/// S10: a slow name lookup answered after the person had moved on and
/// replaced the account being set up.
@MainActor
final class SetupNameLookupTests: XCTestCase {
    /// An answer that comes when told to, cancelled or not, as a server's can.
    private final class Server: @unchecked Sendable {
        private var waiting: CheckedContinuation<String, Never>?
        func answer() async -> String { await withCheckedContinuation { waiting = $0 } }
        @MainActor func reply(_ npub: String) async {
            while waiting == nil { await Task.yield() }
            waiting?.resume(returning: npub)
            waiting = nil
            for _ in 0..<50 { await Task.yield() }
        }
    }

    func testAnAnswerInTimeIsUsedOnce() async {
        let server = Server(), lookup = SetupNameLookup()
        var found: [String] = []
        lookup.start({ await server.answer() }) { found.append((try? $0.get()) ?? "failed") }
        await server.reply("npub1a")
        XCTAssertEqual(found, ["npub1a"])
    }

    func testALateAnswerIsIgnoredAfterLeaving() async {
        let server = Server(), lookup = SetupNameLookup()
        lookup.start({ await server.answer() }) { _ in XCTFail("answered after Back") }
        lookup.cancel()
        await server.reply("npub1a")
    }

    func testOnlyTheNewestLookupAnswers() async {
        let slow = Server(), fast = Server(), lookup = SetupNameLookup()
        var found: [String] = []
        lookup.start({ await slow.answer() }) { _ in XCTFail("the earlier name") }
        lookup.start({ await fast.answer() }) { found.append((try? $0.get()) ?? "failed") }
        await fast.reply("npub1b")
        await slow.reply("npub1a")
        XCTAssertEqual(found, ["npub1b"])
    }
}
