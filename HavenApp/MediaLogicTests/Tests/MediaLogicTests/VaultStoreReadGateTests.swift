import XCTest
@testable import MediaLogic

/// The Vault's store reads after LogePhone 132's crash (2026-12-17): a pill
/// tap for another account fired every other account's store reads at once,
/// and copying one answer into Data trapped when its allocation failed.
final class VaultStoreReadGateTests: XCTestCase {
    private struct Row: Decodable, Equatable { let id: String }

    // MARK: - The answer is taken over, not copied

    func testTakenAnswerDecodesLikeACopy() throws {
        let json = #"{"events":[{"id":"b"},{"id":"a"}],"version":"7"}"#
        let ptr = try XCTUnwrap(strdup(json))
        let data = VaultStoreBytes.take(ptr)
        XCTAssertEqual(data, Data(json.utf8))
        XCTAssertEqual(VaultStoreAnswer.events(data, as: Row.self), [Row(id: "b"), Row(id: "a")])
    }

    func testTakenAnswerUsesTheEnginesBufferItself() throws {
        // A real answer's size (tiny ones may be held inline by Data).
        let rows = (0..<200).map { #"{"id":"\#(String(repeating: "a", count: 63))\#($0 % 10)"}"# }
        let json = #"{"events":["# + rows.joined(separator: ",") + "]}"
        let ptr = try XCTUnwrap(strdup(json))
        let data = VaultStoreBytes.take(ptr)
        XCTAssertEqual(VaultStoreAnswer.events(data, as: Row.self)?.count, 200)
        // No second buffer: the Data's bytes are the engine's allocation.
        data.withUnsafeBytes { XCTAssertEqual($0.baseAddress, UnsafeRawPointer(ptr)) }
    }

    func testTakenErrorAnswerIsNil() throws {
        let ptr = try XCTUnwrap(strdup(#"{"error":"vault read not ready"}"#))
        XCTAssertNil(VaultStoreAnswer.events(VaultStoreBytes.take(ptr), as: Row.self))
    }

    // MARK: - A few reads at a time

    private actor Meter {
        var now = 0, peak = 0, done = 0
        func enter() { now += 1; peak = max(peak, now) }
        func leave() { now -= 1; done += 1 }
    }

    func testABurstOfReadsRunsAtMostLimitAtATime() async {
        let gate = VaultStoreReadGate(limit: 3)
        let meter = Meter()
        // Five other accounts, seven reads each: one account switch.
        await withTaskGroup(of: Int.self) { group in
            for i in 0..<35 {
                group.addTask {
                    await gate.run {
                        await meter.enter()
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        await meter.leave()
                        return i
                    }
                }
            }
            var seen = Set<Int>()
            for await i in group { seen.insert(i) }
            XCTAssertEqual(seen.count, 35, "every read answers")
        }
        let peak = await meter.peak
        let done = await meter.done
        XCTAssertEqual(done, 35)
        XCTAssertLessThanOrEqual(peak, 3, "no more than three answers held at once")
        XCTAssertGreaterThan(peak, 1, "reads still overlap up to the limit")
    }

    func testTheSharedGateKeepsTheBurstSmall() {
        XCTAssertEqual(VaultStoreReadGate.shared.limit, 3)
    }

    func testALimitBelowOneStillLetsReadsThrough() async {
        let gate = VaultStoreReadGate(limit: 0)
        let value = await gate.run { 42 }
        XCTAssertEqual(value, 42)
    }

    // MARK: - A cancelled read is skipped

    private actor Flag {
        var value = false
        func set() { value = true }
    }

    func testAReadCancelledWhileWaitingIsSkippedAndFreesItsSlot() async {
        let gate = VaultStoreReadGate(limit: 1)
        await gate.acquire() // the one slot is taken
        let ran = Flag()
        let waiter = Task { await gate.runUnlessCancelled { await ran.set(); return 1 } }
        try? await Task.sleep(nanoseconds: 20_000_000) // let it queue
        waiter.cancel()
        await gate.release() // hand the slot to the cancelled read
        let answer = await waiter.value
        XCTAssertNil(answer, "a cancelled read gives no answer")
        let didRun = await ran.value
        XCTAssertFalse(didRun, "a cancelled read never runs its body")
        // Its slot went back: the next read runs at once.
        let next = await gate.runUnlessCancelled { 7 }
        XCTAssertEqual(next, 7)
    }

    func testAReadNotCancelledStillRuns() async {
        let gate = VaultStoreReadGate(limit: 1)
        let answer = await gate.runUnlessCancelled { 5 }
        XCTAssertEqual(answer, 5)
    }
}
