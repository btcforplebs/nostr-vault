import SwiftUI

// MARK: - Vault Tab Hold Picker

/// The Vault tab: tap for the tab, press and hold, slide onto a page (Vault,
/// Notes, Media, ...) and let go to open it (`DockHoldMenu`). The same pages,
/// in the same order, as the Vault mode pill, with its red dots. Messages is
/// the last mode, so it is the top row (Logen 2026-11-02), red-dotted while
/// one is unread.
struct VaultTabHoldItem<Label: View>: View {
    let selected: Bool
    let zapsOnly: Bool
    @ObservedObject var relayManager: RelayProcessManager
    /// The news dot, read through relayManager; observed here so it stays live.
    @ObservedObject private var vaultNews = VaultNewsState.shared
    /// Puts the Vault tab on screen (the tab's own tap when it isn't).
    let onTap: () -> Void
    /// On the Duo's side rail: the menu opens beside the tab.
    var beside = false
    @ViewBuilder let label: () -> Label

    @ObservedObject private var section = VaultSection.shared

    private var modes: [VaultMode] {
        VaultMode.allCases.filter { !(zapsOnly && $0 == .likes) }
    }

    private var current: VaultMode { section.showsEmoji ? .emoji : section.showsMedia ? .media : section.listMode }

    var body: some View {
        DockHoldButton(onTap: onTap, entries: entries, onPick: pick, beside: beside, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Vault")
            .accessibilityValue(current.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Hold to pick a Vault page")
            .accessibilityAction { onTap() }
            .accessibilityActions {
                ForEach(modes, id: \.self) { mode in
                    Button(mode.title) { open(mode) }
                }
            }
    }

    private func entries() -> [DockHoldEntry] {
        var news = section.newModes.union(relayManager.newActivityModes)
        // Read when the hold lands, not observed: watching all of DMService
        // rebuilt the tab on every message change (dock perf review 2026-11-29 #1).
        if DMUnreadBadge.shared.count > 0 { news.insert(.messages) }
        // Rows are drawn bottom-up from the tab, so the last entry is the top row.
        return modes.map {
            DockHoldEntry(id: $0.rawValue, title: $0.title, symbol: $0.symbol,
                          isCurrent: $0 == current, hasNews: news.contains($0))
        }
    }

    private func pick(_ id: String) {
        guard let mode = VaultMode(rawValue: id) else { return }
        open(mode)
    }

    /// The Vault list applies the page once it is built: on a first visit
    /// it doesn't exist yet to hear `VaultMode.select()` directly.
    private func open(_ mode: VaultMode) {
        section.pendingMode = mode
        if !selected { onTap() }
    }
}
