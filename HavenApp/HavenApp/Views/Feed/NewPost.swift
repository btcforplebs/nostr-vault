import SwiftUI

/// The one rule for a new note, however it was asked for (the Post button, the
/// folded dock, ⌘N, the widget, the Mac's rail, side bar and menu bar). From
/// the Relays and Groups feeds it goes only to the relays on screen, or nowhere.
@MainActor
final class NewPost: ObservableObject {
    static let shared = NewPost()
    /// Why there is no composer (`NewPostRefusal`).
    @Published var refused: PostRefusal?

    /// The composer for a new note from `feed`; `feed` is nil on another tab.
    /// Without one, the picker opens or the feed says why.
    static func context(from feed: FeedMode?) -> ComposeContext? {
        switch feed {
        case .relays:
            let post = RelaysFeedPost.from(picked: RelaysFeedStore.shared.selection.selected, isBlocked: RelayBlocklist.isBlocked)
            if case .only(let relays) = post { return only(relays) }
            if post == .pickFirst { RelaysFeedStore.shared.showingPicker = true }
            shared.refused = post.refusal
            return nil
        case .groups:
            let post = GroupsFeedPost.now
            if case .only(let relay) = post { return only([relay]) }
            shared.refused = post.refusal
            return nil
        default:
            return ComposeContext(replyTo: nil, quoteTo: nil)
        }
    }

    private static func only(_ relays: [String]) -> ComposeContext {
        ComposeContext(replyTo: nil, quoteTo: nil, targetRelays: relays)
    }

    /// Whether Post has the hold menu. Its types (Poll, Article, Song…) post to
    /// your usual relays, so the Relays and Groups feeds have none, as on Android.
    static func hasFan(in feed: FeedMode) -> Bool { feed != .relays && feed != .groups }
}

extension GroupsFeedPost {
    /// As of now.
    @MainActor static var now: GroupsFeedPost {
        let page = GroupsFeedStore.shared.page
        return from(relay: page.relay?.url, isKnown: page.isKnown, isBlocked: RelayBlocklist.isBlocked)
    }
}

/// Post in a feed without the hold menu. Gone in Groups when there is nowhere
/// to post, as soon as the relay goes on Never Connect. In Relays it stays: it
/// opens the picker, or says why.
struct PlainPostButton<Label: View>: View {
    let feed: FeedMode
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @ObservedObject private var store = GroupsFeedStore.shared
    @ObservedObject private var configService = ConfigService.shared

    var body: some View {
        if feed != .groups || GroupsFeedPost.now.hasButton {
            Button(action: action, label: label)
                .buttonStyle(.plain)
                .accessibilityLabel("Compose new post")
        }
    }
}

/// Says why there is no composer.
struct NewPostRefusal: ViewModifier {
    @ObservedObject private var newPost = NewPost.shared

    func body(content: Content) -> some View {
        content
            .alert(newPost.refused?.title ?? "", isPresented: Binding(
                get: { newPost.refused != nil }, set: { if !$0 { newPost.refused = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(newPost.refused?.message ?? "")
            }
            .onDisappear { newPost.refused = nil }
    }
}
