import SwiftUI

/// The group a link asked to show (`GroupLink`). Set by the iOS deep link
/// router, the Mac URL handler and Requested rows; the root view's
/// `groupPreviewPresenter()` shows it. A value, not a notification: on the Mac
/// the window may not be mounted yet when the link arrives, and a parked value
/// is still there when it mounts (the `MacWindow.pendingCompose` rule).
@MainActor
final class GroupPreviewInbox: ObservableObject {
    static let shared = GroupPreviewInbox()

    enum Page: Equatable {
        case group(GroupLink, fromList: Bool)
        /// A group relay's page, by its address.
        case relay(String)
    }

    struct Shown: Identifiable, Equatable {
        let id = UUID()
        let page: Page
    }

    @Published var shown: Shown?

    /// Shows `link`'s group; one already showing is replaced. `fromList`:
    /// its Open chat goes to the chat behind the Groups list.
    func open(_ link: GroupLink, fromList: Bool = false) {
        guard ConfigService.shared.config.hasCompletedSetup else { return }
        shown = Shown(page: .group(link, fromList: fromList))
    }

    /// Shows the page of the group relay at `url`.
    func open(relay url: String) {
        guard ConfigService.shared.config.hasCompletedSetup else { return }
        shown = Shown(page: .relay(url))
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
            page(shown.page)
                .environmentObject(NostrService.shared)
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 520)
                #endif
        }
    }

    @ViewBuilder
    private func page(_ page: GroupPreviewInbox.Page) -> some View {
        switch page {
        case let .group(link, fromList):
            GroupPreviewView(link: link, fromList: fromList)
        case let .relay(url):
            NavigationStack { GroupRelayView(relayURL: url) { inbox.shown = nil } }
                // Another account has other groups there.
                .onReceive(ConfigService.shared.activeAccountSwitches) { _ in inbox.shown = nil }
        }
    }
}

/// Shows a group's chat in Messages, from a page that may be open over any tab.
@MainActor
enum GroupChatRoute {
    static func show(_ ref: GroupRef) {
        GroupPreviewInbox.shared.shown = nil
        // Once the sheet is on its way down, so the push lands on the list.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
            DMInboxRoute.shared.open(.group(ref))
        }
    }

    /// Shows a group relay's chats in Messages.
    static func show(relay url: String) {
        NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
        DMInboxRoute.shared.open(.relay(url))
    }
}
