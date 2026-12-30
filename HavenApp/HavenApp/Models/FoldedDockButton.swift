import Foundation

/// What the round button beside your picture does while the dock is folded:
/// the same as the open screen's own floating button.
enum FoldedDockButton: Equatable {
    case compose, vaultDashboard, myWeb, myRelays

    /// nil for a screen with only Post, when the sign-in can't sign one.
    static func on(tab: Int, canSign: Bool) -> FoldedDockButton? {
        switch tab {
        case DockScreen.vault.tab: .vaultDashboard
        case DockScreen.wot.tab: .myWeb
        case DockScreen.relays.tab: .myRelays
        default: canSign ? .compose : nil
        }
    }

    var label: String {
        switch self {
        case .compose: "Compose new post"
        case .vaultDashboard: "Vault Dashboard"
        case .myWeb: "My Web"
        case .myRelays: "My Relays"
        }
    }
}
