import SwiftUI

/// The `@` suggestion strip over a DM or group composer (ChatMentionQuery):
/// type `@` and the chat's members show in one row; tap one and the `@word`
/// becomes `@Name` (ChatMentionTokens), turned into `nostr:nprofile1…` at Send.
/// It fetches nothing itself; the chat loads its members' names.
struct ChatMentionSuggestions: ViewModifier {
    @Binding var text: String
    /// The `@Name`s picked here, resolved by the chat's Send.
    @Binding var tokens: ChatMentionTokens
    /// Everyone in the chat (yourself is left out).
    let members: [String]
    let me: String
    @EnvironmentObject private var nostrService: NostrService
    @State private var token: ChatMentionQuery.Token?

    private var results: [String] {
        guard let token else { return [] }
        let named = members.map { (pubkey: $0, name: name($0)) }
        return ChatMentionQuery.suggestions(token.query, members: named, me: me)
    }

    private func name(_ pubkey: String) -> String {
        nostrService.profiles[pubkey]?.bestName ?? String(pubkey.prefix(8)) + "…"
    }

    func body(content: Content) -> some View {
        VStack(spacing: 6) {
            if !results.isEmpty {
                strip
            }
            content
        }
        .onChange(of: text) { old, new in
            token = ChatMentionQuery.token(old: old, new: new)
            if new.isEmpty { tokens.clear() }
        }
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(results, id: \.self) { pubkey in
                    Button { pick(pubkey) } label: {
                        HStack(spacing: 6) {
                            AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 26)
                                .clipShape(Circle())
                            Text(CleanMode.shown(name(pubkey)))
                                .font(.appSystem(size: 14, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .frame(maxWidth: 150, alignment: .leading)
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.havenPurple.opacity(0.1)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mention \(name(pubkey))")
                }
            }
        }
        .transition(.opacity)
    }

    private func pick(_ pubkey: String) {
        guard let token else { return }
        let label = tokens.label(name: nostrService.profiles[pubkey]?.bestName, pubkey: pubkey)
        guard let next = ChatMentionQuery.insert(token, label: label, into: text) else { return }
        self.token = nil
        text = next
    }
}

extension View {
    func chatMentionSuggestions(text: Binding<String>, tokens: Binding<ChatMentionTokens>, members: [String],
                                me: String) -> some View {
        modifier(ChatMentionSuggestions(text: text, tokens: tokens, members: members, me: me))
    }
}
