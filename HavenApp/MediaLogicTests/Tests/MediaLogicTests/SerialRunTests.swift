import XCTest
@testable import MediaLogic

/// V-A5: two quick list changes, each reading the list then writing it back
/// after a wait (the relay round trip), both land.
@MainActor
final class SerialRunTests: XCTestCase {
    func testTwoQuickChangesBothLand() async {
        let serial = SerialRun()
        var list: [String] = []
        func add(_ item: String) async {
            await serial.run {
                let base = list
                try? await Task.sleep(nanoseconds: 20_000_000)
                list = base + [item]
            }
        }
        async let first: Void = add("a")
        async let second: Void = add("b")
        _ = await (first, second)
        XCTAssertEqual(Set(list), ["a", "b"])
    }

    func testRunsInTheOrderAsked() async {
        let serial = SerialRun()
        var order: [Int] = []
        let one = Task { @MainActor in
            await serial.run { try? await Task.sleep(nanoseconds: 30_000_000); order.append(1) }
        }
        await Task.yield()
        let two = Task { @MainActor in await serial.run { order.append(2) } }
        _ = await (one.value, two.value)
        XCTAssertEqual(order, [1, 2])
    }

    func testReturnsTheWorksValue() async {
        let serial = SerialRun()
        let value = await serial.run { 7 }
        XCTAssertEqual(value, 7)
    }
}
