import SwiftUI

extension Binding {
    /// A binding to one element, found by its id each time it is used.
    ///
    /// `$items[index]` crashes when a control outlives its element: a text
    /// field reads its binding once more as it ends editing, after the item
    /// was deleted. Here an element that is gone reads as `last` (how it
    /// looked when the view was drawn) and a write to it is dropped, so a
    /// late control can neither crash nor bring the element back.
    func element<Element: Identifiable>(_ last: Element) -> Binding<Element> where Value == [Element] {
        Binding<Element>(
            get: { wrappedValue.first { $0.id == last.id } ?? last },
            set: { changed in
                guard let index = wrappedValue.firstIndex(where: { $0.id == last.id }) else { return }
                wrappedValue[index] = changed
            }
        )
    }
}
