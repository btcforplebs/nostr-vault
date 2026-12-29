import SwiftUI

/// The Relays screen in the dock: tap for the tab; its hold menu has only
/// Edit dock. On the Duo's side rail, which has its own Edit, it is a plain button.
struct RelaysTabHoldItem<Label: View>: View {
    let selected: Bool
    let onTap: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        DockHoldButton(onTap: onTap, entries: { [] }, onPick: { _ in }, editsDock: true, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Relays")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onTap() }
            .editDockAction(true)
    }
}
