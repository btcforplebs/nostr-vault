import SwiftUI

/// Comments and likes on a song or a podcast show or episode (Audio plan
/// B7): a Like button with its count, a box to comment, then the comments
/// newest first with their replies under them. Only people who pass the WoT
/// gate are shown. Embedded in the episode and show pages and in the
/// player's Comments sheet. Android twin: `ui/screens/audio/AudioCommentsView.kt`.
struct AudioCommentsView: View {
    @StateObject private var loader: AudioCommentsLoader
    @ObservedObject private var nostr = NostrService.shared
    @State private var draft = ""
    @State private var replyingTo: AudioComment?
    @FocusState private var boxFocused: Bool

    init(target: AudioCommentTarget) {
        _loader = StateObject(wrappedValue: AudioCommentsLoader(target: target))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(loader.tally.commentCount == 0 ? "Comments" : "Comments · \(loader.tally.commentCount)")
                    .font(.appSystem(size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                likeButton
            }
            composer
            if loader.tally.comments.isEmpty {
                if loader.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                } else {
                    Text("No comments from your web yet.")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(loader.tally.comments) { comment in
                        row(comment, isReply: false)
                        ForEach(loader.tally.replies[comment.id] ?? []) { reply in
                            row(reply, isReply: true)
                        }
                    }
                }
            }
        }
        .task { await loader.load() }
    }

    private var likeButton: some View {
        Button { loader.like() } label: {
            Label(loader.likeCount == 0 ? "Like" : "\(loader.likeCount)",
                  systemImage: loader.liked ? "heart.fill" : "heart")
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(loader.liked ? .red : .primary)
        }
        .buttonStyle(.bordered)
        .disabled(loader.liked)
        .accessibilityLabel(loader.liked ? "Liked, \(loader.likeCount)" : "Like, \(loader.likeCount)")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let replyingTo {
                HStack(spacing: 6) {
                    Text("Replying to \(name(replyingTo.pubkey))")
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                    Button { self.replyingTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .accessibilityLabel("Cancel reply")
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(replyingTo == nil ? "Add a comment" : "Write a reply", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($boxFocused)
                Button { send() } label: {
                    if loader.isPosting { ProgressView() } else { Image(systemName: "paperplane.fill") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loader.isPosting)
                .accessibilityLabel("Send")
            }
            if let error = loader.postError {
                Text(error).font(.appSystem(size: 12)).foregroundColor(.red)
            }
        }
    }

    private func row(_ c: AudioComment, isReply: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: nostr.profiles[c.pubkey]?.pictureURL, pubkey: c.pubkey, size: isReply ? 26 : 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name(c.pubkey))
                        .font(.appSystem(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(CondensedNoteLine.relativeTime(Date(timeIntervalSince1970: TimeInterval(c.createdAt))))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
                Text(c.content)
                    .font(.appSystem(size: 14))
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    if !isReply {
                        Button("Reply") {
                            replyingTo = c
                            boxFocused = true
                        }
                        .font(.appSystem(size: 12, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundColor(.accentText)
                    }
                    if c.pubkey != nostr.activeHexPubkey {
                        // Pays the commenter and names the comment and its song or episode (B8).
                        AudioZapPill(pubkey: c.pubkey, artist: name(c.pubkey), inset: 8,
                                     item: AudioZapItem(target: loader.target, commentId: c.id), compact: true)
                    }
                }
            }
        }
        .padding(.leading, isReply ? 42 : 0)
    }

    private func name(_ pubkey: String) -> String {
        nostr.profiles[pubkey]?.bestName ?? String(pubkey.prefix(8)) + "…"
    }

    private func send() {
        let text = draft, parent = replyingTo
        Task {
            if await loader.comment(text, replyingTo: parent) {
                draft = ""
                replyingTo = nil
            }
        }
    }
}
