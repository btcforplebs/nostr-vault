import SwiftUI

/// What a tap on a post named without `nostr:` opens from a message. The tap
/// asks where a card's does (`MessageLinkLoader`): the account's own relays,
/// never one named in the link. Until the post is here, its card stands in
/// with the same words and steps.
struct MessagePostLinkView: View {
    let ref: MessageLinks.Ref
    let close: () -> Void
    @ObservedObject private var entry: MessageLinkLoader.Entry

    init(ref: MessageLinks.Ref, close: @escaping () -> Void) {
        self.ref = ref
        self.close = close
        _entry = ObservedObject(wrappedValue: MessageLinkLoader.shared.entry(for: ref))
    }

    /// True when `url` named a post and it is opening. A group's link is left
    /// to the group preview.
    @MainActor
    static func open(_ url: URL) -> Bool {
        guard let ref = MessageLinks.post(from: url), ref.kind != GroupKinds.metadata else { return false }
        PostSheet.show { MessagePostLinkView(ref: ref, close: $0) }
        return true
    }

    private var isHidden: Bool {
        let mutes = MuteListStore.shared.active
        return MessageLinkHide.words(ref: ref, post: entry.post, blocked: ConfigService.shared.activeAccountBlockedHexPubkeys,
                                     mutes: mutes) { mutes.hides($0.note) } != nil
    }

    var body: some View {
        if let post = entry.post, !isHidden {
            MessageLinkScreen(post: post, onDone: close)
        } else {
            NavigationStack {
                ScrollView {
                    MessageLinkCard(ref: ref, names: [:]).padding(16)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done", action: close) }
                }
            }
            .onAppear { if !isHidden { MessageLinkLoader.shared.load(entry) } }
        }
    }
}
