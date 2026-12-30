import SwiftUI

// MARK: - ThreadedReplyNode

struct ThreadedReplyNode: View {
    let reply: FeedNote
    let allNotes: [FeedNote]
    let depth: Int
    var onReply: ((FeedNote) -> Void)? = nil
    var onQuote: ((FeedNote) -> Void)? = nil
    var onProfile: ((String) -> Void)? = nil
    var onMedia: ((URL, [URL]) -> Void)? = nil
    let focusedNoteId: String
    /// Where each row sits, for the one that is tapped (`TappedRowRise`).
    let rowFrames: TappedRowFrames
    /// A reply was tapped: the page is about it now.
    let onPick: (String) -> Void
    /// The first reply a muted word hides: the "Thread contains muted words"
    /// row takes its place (`MutedThreadFold`).
    var mutedRowId: String? = nil
    var onShowMuted: () -> Void = {}

    // Per-note stats, shown inside each reply's card
    var perNoteReactions: [String: [NostrEvent]] = [:]
    var perNoteReposts: [String: [NostrEvent]] = [:]
    var perNoteZaps: [String: [NostrEvent]] = [:]

    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @AppStorage(PostStyle.storageKey) private var postStyleSetting = PostStyle.carded.rawValue
    private var isCarded: Bool { PostStyle(setting: postStyleSetting).isCarded }

    var body: some View {
        if reply.id == mutedRowId {
            MutedThreadRow(onShow: onShowMuted)
                .padding(.horizontal, isCarded ? 0 : 16)
        } else {
            branch
        }
    }

    @ViewBuilder
    private var branch: some View {
        let childReplies = allNotes.filter { $0.parentEventId == reply.id }
            .sorted(by: { $0.createdAt < $1.createdAt })

        let isCurrentFocused = reply.id == focusedNoteId

        VStack(alignment: .leading, spacing: isCarded ? 8 : 0) {
            replyView(isCurrentFocused: isCurrentFocused)
                .postSeam()

            if !childReplies.isEmpty {
                if depth >= 3 {
                    // Prevent excessive indentation squishing on narrow mobile screens
                    Button {
                        onPick(reply.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.appSystem(size: 11, weight: .bold))
                            Text("Show \(childReplies.count) more \(childReplies.count == 1 ? "reply" : "replies")")
                                .font(.appSystem(size: 12, weight: .bold, design: .rounded))
                        }
                        .foregroundColor(Color.accentText)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 12)
                        .background(Color.havenPurple.opacity(0.1))
                        .cornerRadius(8)
                        .padding(.leading, 8)
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        // Thread vertical connecting line
                        Rectangle()
                            .fill(Color.havenPurple.opacity(0.25))
                            .frame(width: 1.5)
                            .padding(.leading, 8)
                            .padding(.trailing, 6)
                            .padding(.vertical, 2)

                        VStack(alignment: .leading, spacing: isCarded ? 8 : 0) {
                            ForEach(childReplies) { child in
                                ThreadedReplyNode(
                                    reply: child,
                                    allNotes: allNotes,
                                    depth: depth + 1,
                                    onReply: onReply,
                                    onQuote: onQuote,
                                    onProfile: onProfile,
                                    onMedia: onMedia,
                                    focusedNoteId: focusedNoteId,
                                    rowFrames: rowFrames,
                                    onPick: onPick,
                                    mutedRowId: mutedRowId,
                                    onShowMuted: onShowMuted,
                                    perNoteReactions: perNoteReactions,
                                    perNoteReposts: perNoteReposts,
                                    perNoteZaps: perNoteZaps
                                )
                                .transition(.threadRow)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func replyView(isCurrentFocused: Bool) -> some View {
        let replyProfile = nostrService.profiles[reply.pubkey]
        let rowData = FeedNoteRowData.resolve(
            for: reply,
            feedService: FeedService.shared,
            nostrService: nostrService
        )

        // Check if this reply has engagement to show
        let hasEngagement = !isCurrentFocused && (
            !groupedReactionsForReply(reply.id).isEmpty ||
            zapTotalForReply(reply.id).count > 0 ||
            repostCountForReply(reply.id) > 0
        )

        VStack(alignment: .leading, spacing: 0) {
            FeedNoteRow(
                note: reply,
                profile: replyProfile,
                rowData: rowData,
                onReply: { onReply?(reply) },
                onQuote: { onQuote?(reply) },
                onProfile: onProfile,
                onMedia: onMedia,
                showParent: false,
                layoutMode: .wide,
                isFocused: isCurrentFocused,
                // Stats sit inside the reply's own card.
                footer: hasEngagement ? AnyView(ThreadNoteEngagementRow(
                    reactions: groupedReactionsForReply(reply.id),
                    zapCount: zapTotalForReply(reply.id).count,
                    zapSats: zapTotalForReply(reply.id).sats,
                    zapReceipts: perNoteZaps[reply.id] ?? [],
                    zapRecipients: ZapReceiptCheck.recipients(author: reply.pubkey, tags: reply.tags),
                    repostCount: repostCountForReply(reply.id)
                )) : nil
            )
        }
        .contentShape(Rectangle())
        .onTapGesture { onPick(reply.id) }
        .threadRow(reply.id, in: rowFrames)
    }

    // Per-note engagement helpers for this reply node
    private func groupedReactionsForReply(_ noteId: String) -> [ReactionGrouping.Group] {
        if configService.config.zapsOnlyMode { return [] }
        let reactions = (perNoteReactions[noteId] ?? []).map { (content: $0.content, pubkey: $0.pubkey, createdAt: $0.created_at, tags: $0.tags) }
        return ReactionGrouping.groups(tagged: reactions)
    }

    private func zapTotalForReply(_ noteId: String) -> (count: Int, sats: Int64) {
        let zaps = perNoteZaps[noteId] ?? []
        var totalSats: Int64 = 0
        for zap in zaps {
            totalSats += Int64(LiveChat.zapAmountSats(receiptTags: zap.tags))
        }
        return (count: zaps.count, sats: totalSats)
    }

    private func repostCountForReply(_ noteId: String) -> Int {
        Set((perNoteReposts[noteId] ?? []).map(\.pubkey)).count
    }
}
