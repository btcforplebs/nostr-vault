import SwiftUI
import PhotosUI

/// The chat's message row: +, the box and Send. Its own view so a keystroke
/// re-renders only this row, not every bubble in DMThreadView's list
/// (NV_APPLE_MAC_PERF_AUDIT_2026_12_12 item 9). The thread keeps the text
/// and only hands the binding down, so it never reads it while rendering.
struct DMComposerBar: View {
    @Binding var text: String
    @Binding var mentions: ChatMentionTokens
    /// Not blocked and not already sending; the box's own words are added here.
    let mayEverSend: Bool
    let isSending: Bool
    let trayItems: Int
    let failedItems: Int
    let attachRoom: Int
    let members: [String]
    let me: String
    let onPicked: ([PhotosPickerItem]) -> Void
    let onVault: ([MediaItem]) -> Void
    let onPaste: () -> Void
    let onSend: () -> Void
    /// Each change of the words, for the chat's draft (B9).
    let onTextChange: (String) -> Void

    private var canSend: Bool {
        mayEverSend && (trayItems > 0 || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            // One + for photos and videos (up to 10, in pick order, DMMultiAttach;
            // NIP-04 takes one), items from your vault, and Paste Photo.
            ChatAttachMenu(room: attachRoom, disabled: isSending,
                           onPicked: onPicked,
                           onVault: onVault,
                           onPaste: onPaste)

            messageField
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.platformSecondaryGroupedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .overlay(
                    RoundedRectangle(cornerRadius: 22)
                        .stroke(Color.borderStrong, lineWidth: 1)
                )

            Button(action: onSend) {
                if isSending {
                    ProgressView()
                        .frame(width: 34, height: 34)
                } else {
                    DMSendButtonLabel(label: DMMultiAttach.label(items: trayItems, failed: failedItems),
                                      enabled: canSend)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .plainRefBar(text: $text, isShown: !isSending)
        // @ suggests the people in this chat; a DM mention adds no p tag.
        .chatMentionSuggestions(text: $text, tokens: $mentions, members: members, me: me)
        .onChange(of: text) { _, new in onTextChange(new) }
    }

    /// iOS: the box whose keyboard Paste also takes a copied photo.
    @ViewBuilder private var messageField: some View {
        #if os(iOS)
        ChatPasteTextView(text: $text, placeholder: "Message...", onPasteMedia: onPaste)
        #else
        TextField("Message...", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .font(.appSystem(size: 15))
            // Return sends, the way every desktop chat client does. Nothing is
            // lost by taking the key: a vertical-axis TextField on macOS ignores
            // plain Return anyway; Option + Return still inserts a newline.
            .onSubmit { onSend() }
        #endif
    }
}
