import SwiftUI

/// The top left of a relay's chats and of each chat there: the relay, which
/// of its chats is open, and a menu that hops between them. Also the ways to
/// the relay's feed and its page.
struct RelayChatsPicker: View {
    let relay: String
    /// nil on the list of chats.
    var current: GroupRef?
    /// The names are cut at this width; the bar gives no useful width of its own.
    let nameWidth: CGFloat
    /// nil: the list of chats.
    let onPick: (GroupRef?) -> Void
    @ObservedObject private var relays = MessagesRelays.shared
    @ObservedObject private var pages = RelayPageStore.shared

    private var relayName: String { CleanMode.shown(pages.name(relay)) }

    var body: some View {
        let chats = relays.relay(relay)?.chats ?? []
        let title = current.map { ref in
            CleanMode.shown(chats.first { $0.ref == ref }?.name ?? GroupService.shared.displayName(ref))
        } ?? String(localized: "Chats")
        Menu {
            Button { onPick(nil) } label: {
                Label("All chats", systemImage: current == nil ? "checkmark" : "bubble.left.and.bubble.right")
            }
            Section {
                ForEach(chats) { chat in
                    Button { if chat.ref != current { onPick(chat.ref) } } label: { row(chat) }
                }
            }
            Section {
                Button { GroupsFeedVisit.open(relay: relay) } label: {
                    Label("\(relayName) in Feed", systemImage: "person.2.wave.2")
                }
                Button { GroupPreviewInbox.shared.open(relay: relay) } label: {
                    Label("About \(relayName)", systemImage: "info.circle")
                }
            }
        } label: {
            label(title)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        .help("Switch chat")
        .fixedSize()
        #endif
        .accessibilityIdentifier("relayChats.picker")
        .accessibilityLabel(Text("\(relayName): \(title)"))
        .accessibilityHint(Text("Switch chat"))
    }

    /// Menus drop tints, so the unread dot is a drawn image.
    @ViewBuilder
    private func row(_ chat: MessagesChat) -> some View {
        let unread = chat.unread > 0 && !chat.quiet
        Label {
            Text(CleanMode.shown(chat.name))
            if unread { Text("Unread") }
        } icon: {
            if chat.ref == current {
                Image(systemName: "checkmark")
            } else if unread {
                MessagesUnreadDot.menuImage
            } else {
                Image(systemName: "person.2")
            }
        }
    }

    private func label(_ title: String) -> some View {
        HStack(spacing: 9) {
            GroupPicture(url: pages.info(relay)?.iconURL, size: 32, mark: "server.rack")
            VStack(alignment: .leading, spacing: 0) {
                HugsUpTo(width: nameWidth) {
                    Text(relayName)
                        .font(.appSystem(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 5) {
                    HugsUpTo(width: nameWidth - 14) {
                        Text(title)
                            .font(.appSystem(size: 16, weight: .bold))
                    }
                    Image(systemName: "chevron.down")
                        .font(.appSystem(size: 9, weight: .bold))
                }
                .foregroundColor(.ink)
            }
            .lineLimit(1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 13)
        .frame(height: 44)
        .contentShape(Capsule())
    }
}

/// As wide as its words, but no wider than `width`, whatever the bar offers.
private struct HugsUpTo: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        return CGSize(width: min(ideal.width, max(width, 0)).rounded(.up), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The top right of a relay's chats: its feed, and its page.
struct RelayChatsButtons: View {
    let relay: String
    /// False: the picture alone, on a narrow bar.
    var saysFeed = true

    var body: some View {
        HStack(spacing: 14) {
            Button { GroupsFeedVisit.open(relay: relay) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.2.wave.2")
                        .font(.appSystem(size: 14, weight: .semibold))
                    if saysFeed {
                        Text("Feed")
                            .font(.appSystem(size: 14, weight: .semibold))
                    }
                }
                .fixedSize()
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .help("This relay in Feed")
            .accessibilityLabel("Feed")
            .accessibilityHint("Shows this relay in Feed")
            .accessibilityIdentifier("relayChats.feed")
            Button { GroupPreviewInbox.shared.open(relay: relay) } label: {
                Image(systemName: "info.circle")
                    .font(.appSystem(size: 16, weight: .semibold))
                    .frame(minWidth: 28, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .help("Relay page")
            .accessibilityLabel("Relay page")
        }
        .foregroundColor(.accentText)
        .buttonStyle(.plain)
    }
}

/// The picker in the bar of a pushed relay screen, beside Back.
struct RelayChatsBar: ViewModifier {
    let relay: String
    var current: GroupRef?
    /// Used until the page has measured itself. 0 when the page was pushed
    /// before the screen under it was ever laid out (from the Groups feed).
    let width: CGFloat
    let beside: Beside
    let onPick: (GroupRef?) -> Void
    @State private var measured: CGFloat = 0

    /// What sits on the bar's right.
    enum Beside {
        /// Feed, as a word or its picture alone, and the relay page.
        case feed, feedPicture
        /// The group page, and the voice room's button.
        case page, voiceAndPage

        /// Everything in the bar but the names, at text size 1. Measured on
        /// iOS 26.5 and 27.0, a few points to spare: names any wider make the
        /// bar fold its right side into a "…" menu, for good.
        fileprivate var taken: (fixed: CGFloat, words: CGFloat) {
            switch self {
            case .feed: (241, 58)
            case .feedPicture: (236, 24)
            case .page: (206, 16)
            case .voiceAndPage: (248, 70)
            }
        }

        @MainActor
        private static var scale: CGFloat { max(CGFloat(ConfigService.shared.config.textSizeScale), 1) }

        /// Room for "Chats" and its arrow, so that is never cut.
        @MainActor
        private static var chats: CGFloat { 16 + 46 * scale }

        @MainActor
        fileprivate func names(in width: CGFloat) -> CGFloat {
            let room = width - taken.fixed - taken.words * Self.scale
            switch self {
            case .feed, .feedPicture: return max(room, Self.chats)
            case .page, .voiceAndPage: return max(room, 52)
            }
        }

        /// A relay's list of chats. The word goes where it would leave no
        /// room for "Chats". An unknown width (0) is taken to be the window's.
        @MainActor
        static func list(in width: CGFloat) -> Beside {
            let width = width > 0 ? width : windowWidth
            return width - Beside.feed.taken.fixed - Beside.feed.taken.words * scale < chats + 6 ? .feedPicture : .feed
        }

        @MainActor
        private static var windowWidth: CGFloat {
            #if os(iOS)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.bounds.width ?? 0
            #else
            return .infinity // a Mac bar is wide enough for the word
            #endif
        }
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured = $0 }
            #if os(iOS)
            // Back is an arrow alone, so the names get the room.
            .toolbarRole(.editor)
            .hidingMessagesBarTitle()
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { ChromeMorphCapsule(alignment: .leading, isEnabled: false) { picker } }
                    .hidingSharedToolbarBackground()
                #else
                ToolbarItem(placement: .navigation) { picker }
                #endif
            }
    }

    private var picker: some View {
        RelayChatsPicker(relay: relay, current: current, nameWidth: min(beside.names(in: measured > 0 ? measured : width), 200), onPick: onPick)
    }
}

/// `RelayChatsBar` on an open chat; nothing where there is no list to hop in
/// (a sheet, a search result, the iPad's right pane).
struct HopsRelayChats: ViewModifier {
    let ref: GroupRef
    let width: CGFloat
    /// The voice room's Join sits beside the group page button.
    let hasRoom: Bool
    let onHop: ((GroupRef?) -> Void)?

    func body(content: Content) -> some View {
        if let onHop {
            content.modifier(RelayChatsBar(relay: ref.relayURL, current: ref, width: width,
                                           beside: hasRoom ? .voiceAndPage : .page, onPick: onHop))
        } else {
            content
        }
    }
}

/// The same, over the iPad's left pane: Back, the picker, the feed and the page.
struct RelayChatsPaneBar: View {
    let relay: String
    let onBack: () -> Void
    let onPick: (GroupRef?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .foregroundColor(.accentText)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Messages")
            RelayChatsPicker(relay: relay, nameWidth: 104, onPick: onPick)
            Spacer(minLength: 0)
            RelayChatsButtons(relay: relay)
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
    }
}
