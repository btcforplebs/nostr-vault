import SwiftUI
import XCTest
@testable import MediaLogic

/// A control can use its binding once more after its element is gone
/// (TestFlight builds 70, 143 and 146: index out of range). Looked up by id,
/// that late read is safe and a late write changes nothing.
final class ElementBindingTests: XCTestCase {
    private struct Item: Identifiable, Equatable {
        let id: Int
        var text: String
    }

    private final class Store<Value> {
        var value: Value
        var writes = 0
        init(_ value: Value) { self.value = value }
        var binding: Binding<Value> {
            Binding(get: { self.value }, set: { self.value = $0; self.writes += 1 })
        }
    }

    func testReadsAndWritesItsElement() {
        let store = Store([Item(id: 1, text: "a"), Item(id: 2, text: "b")])
        let second = store.binding.element(store.value[1])
        second.text.wrappedValue = "new"
        XCTAssertEqual(second.wrappedValue.text, "new")
        XCTAssertEqual(store.value, [Item(id: 1, text: "a"), Item(id: 2, text: "new")])
    }

    /// The Meme editor: the last caption is deleted while its field is open.
    func testDeletedLastElementReadsAsItWasAndDropsWrites() {
        let store = Store([Item(id: 1, text: "a"), Item(id: 2, text: "b")])
        let text = store.binding.element(store.value[1]).text
        store.value.remove(at: 1)
        XCTAssertEqual(text.wrappedValue, "b")
        text.wrappedValue = "late"
        XCTAssertEqual(store.value, [Item(id: 1, text: "a")])
        XCTAssertEqual(store.writes, 0)
    }

    /// Deleting an earlier element must not point a control at its neighbour.
    func testStaysOnItsElementWhenAnEarlierOneIsDeleted() {
        let store = Store([Item(id: 1, text: "a"), Item(id: 2, text: "b"), Item(id: 3, text: "c")])
        let second = store.binding.element(store.value[1])
        store.value.remove(at: 0)
        second.text.wrappedValue = "new"
        XCTAssertEqual(store.value, [Item(id: 2, text: "new"), Item(id: 3, text: "c")])
    }

    /// List recovery's Review: Save or Cancel sets the parent's rows to nil.
    /// A late tick must leave them nil, not bring the merge back.
    func testLateTickAfterReviewClosesChangesNothing() {
        let row = ListVersionMerge.Row(key: "p\u{0}a", tag: ["p", "a"], isPrivate: false)
        let store = Store<[ListVersionMerge.Row]?>([row])
        let rows = Binding(get: { store.value ?? [] }, set: { store.value = $0; store.writes += 1 })
        let tick = rows.element(row).ticked
        store.value = nil
        XCTAssertTrue(tick.wrappedValue)
        tick.wrappedValue = false
        XCTAssertNil(store.value)
        XCTAssertEqual(store.writes, 0)
    }
}
