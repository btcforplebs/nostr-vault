import SwiftUI

extension GroupsFeedPost {
    /// As of now.
    @MainActor static var now: GroupsFeedPost {
        let page = GroupsFeedStore.shared.page
        return from(relay: page.relay?.url, isKnown: page.isKnown, isBlocked: RelayBlocklist.isBlocked)
    }

    /// The composer for a new post from Groups, for the relay on screen only.
    /// nil when there is nowhere to post: the feed says why (`GroupsFeedPostRefusal`).
    @MainActor static func compose() -> ComposeContext? {
        let post = now
        guard case .only(let relay) = post else {
            GroupsFeedSheet.shared.refused = post
            return nil
        }
        return ComposeContext(replyTo: nil, quoteTo: nil, targetRelays: [relay])
    }
}

/// Post in the Groups feed. A plain button: the types the other feeds fan out
/// (Poll, Article, Song…) post to your usual relays. Gone when there is
/// nowhere to post, as soon as the relay goes on Never Connect.
struct GroupsFeedPostButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @ObservedObject private var store = GroupsFeedStore.shared
    @ObservedObject private var configService = ConfigService.shared

    var body: some View {
        if GroupsFeedPost.now.hasButton {
            Button(action: action, label: label)
                .buttonStyle(.plain)
                .accessibilityLabel("Compose new post")
        }
    }
}

/// Says why there is no composer.
struct GroupsFeedPostRefusal: ViewModifier {
    @ObservedObject private var sheet = GroupsFeedSheet.shared

    func body(content: Content) -> some View {
        content
            .alert(sheet.refused?.refusal?.title ?? "", isPresented: Binding(
                get: { sheet.refused != nil }, set: { if !$0 { sheet.refused = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sheet.refused?.refusal?.message ?? "")
            }
            .onDisappear { sheet.refused = nil }
    }
}
