import SwiftUI

/// What the sections of a group's page (`GroupInfoView`) share: the card, the
/// heading, a person's face, and reading its messages once per change.

/// The messages of a page, judged and taken apart.
struct GroupPageContent {
    var activity = GroupPage.Activity(rows: [], held: [])
    var media: [GroupPage.Media] = []
    var links: [GroupPage.Link] = []
    var parts: (GroupMessage) -> GroupPage.Parts = { _ in GroupPage.Parts() }
}

/// Takes each message apart once, however often the page redraws. Who may
/// show is judged on every draw, so a follow or a block applies at once.
@MainActor
final class GroupPageReader {
    /// Bare blob links are looked up in this many of the newest messages.
    static let probed = 60

    private var cache: [String: GroupPage.Parts] = [:]
    private var probedCount = 0

    static func fold(_ m: GroupMessage, gate: WebGate.Web, me: String, revealed: Set<String>) -> GroupWebFold.Fold {
        GroupWebFold.fold(id: m.id, sender: m.senderPubkey, fromMe: m.isFromMe, content: m.content,
                          replyTo: m.replyTo, in: gate, me: me, revealed: revealed)
    }

    func read(_ messages: [GroupMessage], probed: [String: String], revealed: Set<String>,
              gate: WebGate.Web, me: String) -> GroupPageContent {
        if probed.count != probedCount {
            cache.removeAll()
            probedCount = probed.count
        }
        let folds = Dictionary(messages.map { ($0.id, Self.fold($0, gate: gate, me: me, revealed: revealed)) },
                               uniquingKeysWith: { first, _ in first })
        let shown = messages.filter { folds[$0.id] == .shown }
        let parts: (GroupMessage) -> GroupPage.Parts = { [self] m in
            if let known = cache[m.id] { return known }
            let types = m.mediaTypes.merging(probed.filter { !$0.value.isEmpty }) { own, _ in own }
            let made = GroupPage.parts(m, types: types)
            cache[m.id] = made
            return made
        }
        return GroupPageContent(activity: GroupPage.activity(messages) { folds[$0.id] ?? .outside },
                                media: GroupPage.media(shown, parts: parts),
                                links: GroupPage.links(shown, parts: parts),
                                parts: parts)
    }
}

/// A heading, an optional button at its right, and what is under it.
struct GroupPageSection<More: View, Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var more: () -> More
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.appSystem(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                more()
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.accentText)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            content()
        }
    }
}

extension GroupPageSection where More == EmptyView {
    init(title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, more: { EmptyView() }, content: content)
    }
}

/// The square mark at the front of a link's or the relay's row.
struct GroupPageMark: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.appSystem(size: 15, weight: .semibold))
            .foregroundColor(.accentText)
            .frame(width: 36, height: 36)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.havenPurple.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// A person's picture. Someone outside your web gets their constellation:
/// their picture is never fetched, since its host would learn you looked.
struct GroupPageFace: View {
    let pubkey: String
    let size: CGFloat
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var feed = FeedService.shared

    var body: some View {
        AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: size,
                   load: GroupVoiceSpeakerPick.showsFace(pubkey, in: feed.feedGate, me: GroupService.shared.account))
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

/// The line between two rows of a card, clear of the picture before it.
struct GroupPageDivider: View {
    var body: some View {
        Divider().padding(.leading, 60).padding(.trailing, 14)
    }
}

extension View {
    /// The page's rounded card.
    func groupPageCard() -> some View {
        background(Color.platformSecondaryGroupedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// A person's profile over the page, as the chat opens it.
    func groupProfileSheet(_ shown: Binding<IdentifiableString?>) -> some View {
        sheet(item: shown) { p in
            ProfileView(pubkey: p.id, onDismiss: { shown.wrappedValue = nil })
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 520)
                #endif
        }
    }
}
