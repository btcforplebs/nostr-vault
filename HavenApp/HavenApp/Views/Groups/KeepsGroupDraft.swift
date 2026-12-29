import SwiftUI

/// Half-typed words wait for the chat to open again, as a private chat's do
/// (DMDrafts: in memory, gone on an account switch). They belong to the
/// account the chat was opened as: with both accounts in the group the chat
/// stays open through a switch, so `onSwitch` gets the account left, to keep
/// what it typed (ChatHeldMessages) and close the chat, and the box is emptied.
struct KeepsGroupDraft: ViewModifier {
    let ref: GroupRef
    /// The account active now.
    let account: String
    @Binding var openedAs: String?
    @Binding var draft: String
    @Binding var mentions: ChatMentionTokens
    let onSwitch: (_ left: String) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { open(as: account) }
            .onChange(of: account) { _, active in
                guard DMChatAccountGuard.mustClose(openedAs: openedAs, active: active) else { return open(as: active) }
                onSwitch(openedAs ?? "")
                draft = ""
                mentions = ChatMentionTokens()
            }
            .onChange(of: draft) { _, _ in keep() }
            .onChange(of: mentions) { _, _ in keep() }
    }

    private func open(as active: String) {
        if openedAs == nil, !active.isEmpty { openedAs = active }
        guard draft.isEmpty, let openedAs = openedAs ?? (active.isEmpty ? nil : active),
              let kept = DMDrafts.shared.draft(account: openedAs, counterparty: ref.canonicalId) else { return }
        (draft, mentions) = kept
    }

    private func keep() {
        guard let openedAs else { return }
        DMDrafts.shared.set(draft, mentions: mentions, account: openedAs, counterparty: ref.canonicalId)
    }
}
