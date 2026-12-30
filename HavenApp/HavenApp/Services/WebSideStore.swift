import Foundation

/// Which side the WoT tab shows. It stays on the one you left, on this
/// device, over a restart too.
@MainActor
final class WebSideStore: ObservableObject {
    static let shared = WebSideStore()
    private static let key = "nv-web-side"

    @Published private(set) var side: WebSide

    private init() {
        side = .restored(UserDefaults.standard.string(forKey: Self.key))
    }

    func flip() { show(side.other) }

    func show(_ next: WebSide) {
        guard next != side else { return }
        side = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.key)
    }
}
