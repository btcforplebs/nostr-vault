import SwiftUI

// MARK: - WoT Tab Hold Picker

/// The WoT tab: tap for the globe, swipe up (or hold) and slide onto a level
/// of your web or Search, let go to open it (`DockHoldMenu`). The levels are
/// the globe's own top-left menu's, Everyone right above the finger; Search
/// is on top, past a line.
struct WOTTabHoldItem<Label: View>: View {
    let selected: Bool
    /// Selects or reselects the tab (the tab's own tap).
    let onTap: () -> Void
    /// Puts the WoT tab on screen.
    let show: () -> Void
    /// On the Duo's side rail: the menu opens beside the tab.
    var beside = false
    @ViewBuilder let label: () -> Label

    var body: some View {
        DockHoldButton(onTap: onTap, entries: entries, onPick: pick, beside: beside,
                       thumbCentered: true, editsDock: !beside, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("WoT")
            .accessibilityValue(WOTDockRoute.shared.current.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Swipe up to pick a level of your web, or Search")
            .accessibilityAction { onTap() }
            .editDockAction(!beside)
            .accessibilityActions {
                ForEach(WOTDockRoute.shared.layers, id: \.self) { layer in
                    Button(layer.title) { open(.layer(layer)) }
                }
                Button("Search") { open(.search) }
            }
    }

    private func entries() -> [DockHoldEntry] {
        let route = WOTDockRoute.shared
        return WOTDockMenu.items(layers: route.layers, current: selected ? route.current : nil)
            .map(DockHoldEntry.init)
    }

    private func pick(_ id: String) {
        guard let picked = WOTDockMenu.pick(id) else { return }
        open(picked)
    }

    private func open(_ picked: WOTDockMenu.Pick) {
        switch picked {
        case .layer(let layer):
            WOTDockRoute.shared.open(layer)
            show()
        case .search:
            // As ⌘F and the widget's Search: the globe takes the request when
            // it appears, or at once when it is already up.
            SearchFocusRequest.request()
            show()
            NotificationCenter.default.post(name: .havenFocusSearch, object: nil)
        }
    }
}
