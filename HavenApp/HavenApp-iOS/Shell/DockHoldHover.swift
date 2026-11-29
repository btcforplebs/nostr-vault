import SwiftUI

// MARK: - Dock Hold Menu Hover

/// The row under the finger in the open dock hold menu. Kept apart from
/// `DockHoldMenu`, which every dock button observes, so a slide across the
/// menu redraws only the rows, not the bar under it (dock perf review
/// 2026-11-29 #2).
@MainActor
final class DockHoldHover: ObservableObject {
    static let shared = DockHoldHover()
    @Published var id: String?
}

/// The open menu's rows. The only view that watches `DockHoldHover`; each
/// row is compared on `(entry, hovered)`, so a hover change rebuilds this
/// list and redraws only the row left and the row reached.
struct DockHoldMenuRows: View {
    let entries: [DockHoldEntry]
    @ObservedObject private var hover = DockHoldHover.shared

    var body: some View {
        ForEach(entries.reversed()) { entry in
            DockHoldMenuRow(entry: entry, hovered: hover.id == entry.id)
                .equatable()
            if entry.dividerBelow {
                Divider()
                    .frame(width: 190)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
            }
        }
    }
}
