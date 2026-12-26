import SwiftUI

/// The group a link asked to show (`GroupLink`). Set by the iOS deep link
/// router, the Mac URL handler and Requested rows; the root view's
/// `groupPreviewPresenter()` shows it. A value, not a notification: on the Mac
/// the window may not be mounted yet when the link arrives, and a parked value
/// is still there when it mounts (the `MacWindow.pendingCompose` rule).
@MainActor
final class GroupPreviewInbox: ObservableObject {
    static let shared = GroupPreviewInbox()

    struct Shown: Identifiable, Equatable {
        let id = UUID()
        let link: GroupLink
        var fromList = false
    }

    @Published var shown: Shown?

    /// Shows `link`'s group; one already showing is replaced. `fromList`:
    /// its Open chat goes to the chat behind the Groups list.
    func open(_ link: GroupLink, fromList: Bool = false) {
        guard ConfigService.shared.config.hasCompletedSetup else { return }
        shown = Shown(link: link, fromList: fromList)
    }
}

extension View {
    /// Presents the group preview a link asked for (iOS ContentView, Mac main window).
    func groupPreviewPresenter() -> some View { modifier(GroupPreviewPresenter()) }
}

private struct GroupPreviewPresenter: ViewModifier {
    @ObservedObject private var inbox = GroupPreviewInbox.shared

    func body(content: Content) -> some View {
        content.sheet(item: $inbox.shown) { shown in
            GroupPreviewView(link: shown.link, fromList: shown.fromList)
                .environmentObject(NostrService.shared)
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 520)
                #endif
        }
    }
}
