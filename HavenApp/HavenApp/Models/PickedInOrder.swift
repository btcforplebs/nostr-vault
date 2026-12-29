import Foundation

/// What is ticked in a picker, in the order it was tapped. Goes by `link`, not
/// by the whole item, so a list that loads again keeps its ticks.
struct PickedInOrder<Item> {
    let link: KeyPath<Item, URL>
    private(set) var items: [Item] = []

    init(by link: KeyPath<Item, URL>) { self.link = link }

    /// 1 for the first tapped; nil when not ticked.
    func position(of item: Item) -> Int? {
        items.firstIndex { $0[keyPath: link] == item[keyPath: link] }.map { $0 + 1 }
    }

    mutating func tap(_ item: Item, max: Int) {
        if let position = position(of: item) {
            items.remove(at: position - 1)
        } else if items.count < max {
            items.append(item)
        }
    }
}
