import SwiftUI
import Combine

extension NoteDetailView {
    func mainNoteSection() -> some View {
        let profile = nostrService.profiles[focusedNote.pubkey]
        let rowData = FeedNoteRowData.resolve(
            for: focusedNote,
            feedService: feedService,
            nostrService: nostrService
        )
        let hasEngagement = (!insideReactions.isEmpty && !configService.config.zapsOnlyMode) || !detailedZaps.isEmpty || !insideReposts.isEmpty

        // It rises from its row and grows to its size (`TappedRowRise`,
        // `OpenSwap`). The stack is there for the transition, which reaches
        // only what a view contains.
        return VStack(spacing: 0) {
            mainNoteLayout(profile: profile, rowData: rowData, hasEngagement: hasEngagement)
                .risesFromRow(focusedNote.id, in: rowFrames)
        }
        .transition(.asymmetric(insertion: .openArrival, removal: .takeTurns))
        .id(focusedNote.id)
        .padding(.horizontal, isCarded ? 16 : 0)
        .postSeam()
    }

    /// Carded / Uncarded: whether posts on this page sit in cards.
    var isCarded: Bool { PostStyle(setting: postStyleSetting).isCarded }

    @ViewBuilder
    private func mainNoteLayout(profile: FeedProfile?, rowData: FeedNoteRowData, hasEngagement: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // "X reposted" over the note the repost opened, while it's the
            // one in focus. A row that still carries its reposter draws the
            // line itself.
            if let reposter = repostedBy, focusedNote.id == note.id, focusedNote.repostedBy == nil {
                RepostedByLine(name: nostrService.profiles[reposter]?.bestName ?? CondensedNoteLine.shortKey(reposter)) {
                    showingProfilePubkey = reposter
                }
                .padding(.leading, 52)
                .padding(.bottom, 6)
            }

            // Its pictures keep the shape they open with (no late resize).
            HoldsMediaShapes(holds: focusedNote.id != note.id) {
                FeedNoteRow(
                    note: focusedNote,
                    profile: profile,
                    rowData: rowData,
                    onReply: {
                        composeContext = ComposeContext(replyTo: feedService.replyTarget(for: focusedNote), quoteTo: nil)
                    },
                    onQuote: {
                        composeContext = ComposeContext(replyTo: nil, quoteTo: feedService.quoteTarget(for: focusedNote))
                    },
                    onProfile: { pubkey in
                        showingProfilePubkey = pubkey
                    },
                    onMedia: { url, urls in
                        showingMediaUrl = IdentifiableURL(url: url, allURLs: urls)
                    },
                    showParent: false,
                    layoutMode: .wide,
                    isFocused: true,
                    suppressCardStyling: true
                )
            }

            if hasEngagement && revealsBelow {
                engagementDetailSection
                    .transition(.opacity)
            }
        }
        .if(isCarded) { $0.mainNoteCard(focusedNote.id, in: rowFrames) }
        .if(!isCarded) { $0.mainNoteFlat(focusedNote.id, in: rowFrames) }
    }

    @ViewBuilder
    func threadHistory(_ parents: [FeedNote], proxy: ScrollViewProxy) -> some View {
        if condensedReplies {
            // The conversation above, one line per note, oldest at the top.
            VStack(alignment: .leading, spacing: 2) {
                // Notes above it by someone you blocked are left out, as in
                // the full history.
                ForEach(BlockedPeople.visibleNotes(parents, blocked: configService.activeAccountBlockedHexPubkeys) { $0.pubkey }) { parent in
                    condensedLine(for: parent, depth: 0, proxy: proxy)
                }
            }
            .threadCard()
            .padding(.horizontal, isCarded ? 16 : 0)
        } else {
            fullThreadHistory(parents, proxy: proxy)
        }
    }

    private func fullThreadHistory(_ parents: [FeedNote], proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: isCarded ? 12 : 0) {
            // Notes above it by someone you blocked are left out.
            ForEach(BlockedPeople.visibleNotes(parents, blocked: configService.activeAccountBlockedHexPubkeys) { $0.pubkey }) { parent in
                let parentProfile = nostrService.profiles[parent.pubkey]

                VStack(alignment: .leading, spacing: 0) {
                    let rowData = FeedNoteRowData.resolve(
                        for: parent,
                        feedService: feedService,
                        nostrService: nostrService
                    )

                    // Check if this parent has engagement to show
                    let hasEngagement = parent.id != focusedNoteId && (
                        !groupedReactionsForNote(parent.id).isEmpty ||
                        zapTotalForNote(parent.id).count > 0 ||
                        repostCountForNote(parent.id) > 0
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        FeedNoteRow(
                            note: parent,
                            profile: parentProfile,
                            rowData: rowData,
                            onReply: {
                                composeContext = ComposeContext(replyTo: parent, quoteTo: nil)
                            },
                            onQuote: {
                                composeContext = ComposeContext(replyTo: nil, quoteTo: feedService.quoteTarget(for: parent))
                            },
                            onProfile: { pubkey in
                                showingProfilePubkey = pubkey
                            },
                            onMedia: { url, urls in
                                showingMediaUrl = IdentifiableURL(url: url, allURLs: urls)
                            },
                            showParent: false,
                            layoutMode: .wide,
                            isFocused: parent.id == focusedNoteId,
                            // Stats sit inside the note's own card.
                            footer: hasEngagement ? AnyView(ThreadNoteEngagementRow(
                                reactions: groupedReactionsForNote(parent.id),
                                zapCount: zapTotalForNote(parent.id).count,
                                zapSats: zapTotalForNote(parent.id).sats,
                                zapReceipts: perNoteZaps[parent.id] ?? [],
                                zapRecipients: ZapReceiptCheck.recipients(author: parent.pubkey, tags: parent.tags),
                                repostCount: repostCountForNote(parent.id)
                            )) : nil
                        )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { openReply(parent.id, proxy) }
                    .threadRow(parent.id, in: rowFrames)
                    .padding(.horizontal, isCarded ? 16 : 0)
                    .postSeam()
                }
                .transition(.threadRow)
            }

            if isLoadingParents {
                FeedNoteSkeletonRow()
                    .padding(.horizontal, 16)
            }
        }
    }

    /// Whether the note shown full size is by someone you blocked. Read from
    /// the live block list, so a block made on this page applies at once.
    var focusedNoteBlockState: BlockedPeople.FocusedNote {
        BlockedPeople.focusedNote(author: focusedNote.pubkey, isOpenedNote: focusedNote.id == note.id,
                                  blocked: configService.activeAccountBlockedHexPubkeys)
    }

    /// Takes the place of the note you opened once you block its author.
    /// Their replies and quotes go with it.
    var blockedNotePlaceholder: some View {
        Label("You blocked this person", systemImage: "hand.raised.fill")
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(Color.platformSecondaryGroupedBackground)
            .cornerRadius(12)
            .padding(.horizontal, 16)
    }

    /// Quotes, highlights and other responses, under the replies.
    @ViewBuilder
    var otherResponsesSection: some View {
        // Read at draw time, so blocking someone takes their quotes out at once.
        // One gate: blocked and muted go, outside your web waits behind the
        // same fold as replies.
        let gate = replyGate
        let always = replyAlwaysShown
        let judged = otherResponses.map { ($0, WebGate.judge(.feed($0), in: gate, always: always)) }
        let split = (inside: judged.filter { $0.1 == .inside }.map(\.0),
                     outside: judged.filter { $0.1 == .outside || $0.1 == .loose }.map(\.0))
        // With the fold rows switched off, quotes from outside your web are
        // only in the Vault's Outside list.
        let folds = configService.config.showsOutsideUnderPosts
        let open = showsOutsideReplies && folds
        let shown = open ? split.inside + split.outside : split.inside
        if folds && !split.outside.isEmpty && !open && shown.isEmpty {
            outsideWebButton(count: split.outside.count, noun: "quote")
                .padding(.top, 20)
        }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Quotes & highlights")
                    .font(.appSystem(size: 15, weight: .bold))
                    .padding(.horizontal, 16)
                ForEach(shown) { response in
                    OtherResponseCard(note: response, profile: nostrService.profiles[response.pubkey])
                        .padding(.horizontal, 16)
                }
                if folds && !split.outside.isEmpty && !open {
                    outsideWebButton(count: split.outside.count, noun: "quote")
                }
            }
            .padding(.top, 20)
        }
    }

    func repliesSection(proxy: ScrollViewProxy) -> some View {
        // Read from the pool built outside body (`ThreadReplyPool`): a redraw
        // (each keystroke in the reply sheet was one) no longer scans memory.
        let split = currentReplyPool
        // With the fold rows switched off, replies from outside your web are
        // only in the Vault's Outside list: no row, and never opened.
        let folds = configService.config.showsOutsideUnderPosts
        let open = showsOutsideReplies && folds
        let replies = open ? split.inside + split.outside : split.inside
        let outsideCount = open || !folds ? 0 : split.outside.count
        // What the views draw from: the opened note, the notes above it, and
        // the replies under it that pass `threadReplies`.
        // The opened note is in `context` and, once focus moves to its
        // parent, also a direct reply: keep one copy (ForEach needs unique ids).
        var seenIds = Set<String>()
        let everyone = (split.context + replies).filter { seenIds.insert($0.id).inserted }
        let targetId = replyTargetId
        // What a muted word hides is one row, until Show (`MutedThreadFold`).
        let (pool, mutedRowId) = MutedThreadFold.replies(in: everyone, under: targetId,
                                                         muted: showsMuted ? [] : split.wordMuted)
        let currentReplies = pool.filter { $0.parentEventId == targetId }
            .sorted(by: { $0.createdAt < $1.createdAt })

        return VStack(alignment: .leading, spacing: 12) {
            // Replies already in memory — the one you just posted included —
            // show at once. The spinner is only for an empty page.
            if isLoadingReplies && currentReplies.isEmpty {
                // Subtle loading indicator — replies are being buffered
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.havenPurple)
                    Text("Loading replies\u{2026}")
                        .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .transition(.takeTurns)
            } else if currentReplies.isEmpty && outsideCount > 0 {
                outsideWebButton(count: outsideCount, noun: "reply")
                    .padding(.vertical, 12)
            } else if currentReplies.isEmpty {
                Text("No replies yet")
                    .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .transition(.takeTurns)
            } else {
                Text("Replies")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.5)
                    .padding(.bottom, 2)
                    .padding(.horizontal, 16)

                repliesList(currentReplies, pool: pool, mutedRowId: mutedRowId, proxy: proxy)
                if outsideCount > 0 {
                    outsideWebButton(count: outsideCount, noun: "reply")
                }
            }
        }
    }

    /// "N replies from outside your web": opens the fold for this thread's
    /// replies and quotes alike.
    func outsideWebButton(count: Int, noun: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { showsOutsideReplies = true }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                Text(TrustGate.outsideLabel(count: count, noun: noun))
                    .font(.appSystem(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.appSystem(size: 11, weight: .semibold))
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("thread.outsideYourWeb")
    }

    /// The reply tree. Full: every reply keeps its own card and its own action
    /// bar. Condensed: one card of lines, nested under what they answer; tap
    /// a line and it becomes the note you are reading, full size.
    @ViewBuilder
    private func repliesList(_ currentReplies: [FeedNote], pool: [FeedNote], mutedRowId: String?, proxy: ScrollViewProxy) -> some View {
        if condensedReplies {
            let tree = FeedThreadGrouping.replyTree(under: repliesParentId, in: pool)
            let replyCounts = ThreadReplyCounts.byParent(pool, parentId: \.parentEventId)
            // Lazy, like the full list below: only the lines on screen are
            // built when the page opens.
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(tree) { entry in
                    if entry.id == mutedRowId {
                        MutedThreadRow { showsMuted = true }
                            .padding(.leading, CondensedNoteLine.indentWidth(forDepth: entry.depth) + 8)
                            .padding(.trailing, 8)
                    } else {
                        condensedLine(for: entry.note, depth: entry.depth, replyCounts: replyCounts, proxy: proxy)
                    }
                }
            }
            .threadCard()
            .padding(.horizontal, isCarded ? 16 : 0)
            .transition(.threadRow)
        } else {
            fullRepliesList(currentReplies, pool: pool, mutedRowId: mutedRowId, proxy: proxy)
        }
    }

    /// What replies answer: the focused note, or the note a bare repost carries.
    private var repliesParentId: String {
        (focusedNote.kind == 6 && focusedNote.repostedEventId != nil) ? focusedNote.repostedEventId! : focusedNote.id
    }

    /// One condensed line, as the threaded feed draws it: a bare repost shows
    /// the note it carries, credited to its author.
    private func condensedLine(for note: FeedNote, depth: Int, replyCounts: [String: Int] = [:], proxy: ScrollViewProxy) -> some View {
        let rowData = FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService)
        let original = (note.kind == 6 && note.content.isEmpty) ? rowData.resolvedOriginal : nil
        let shown = original ?? note
        let replyCount = replyCounts[note.id] ?? 0
        let override = original.map { $0.condensedTitle ?? $0.content }
        let live = LiveNoteCleanup.cleaned(content: override ?? shown.content, mediaURLs: shown.mediaURLs,
                                           find: { feedService.findNote(id: $0) })
        let line = CondensedNoteLine(
            note: note,
            profile: nostrService.profiles[shown.pubkey],
            displayPubkey: original?.pubkey,
            original: original,
            depth: depth,
            replyCount: replyCount,
            contentOverride: live?.content ?? override,
            postedAt: original.map { $0.originalCreatedAt ?? $0.createdAt },
            mediaURLs: live?.mediaURLs ?? shown.mediaURLs,
            engagement: CondensedEngagement(
                reactions: rowData.zapsOnlyMode ? 0 : rowData.stats.reactions,
                reposts: rowData.stats.reposts
            ),
            onProfile: { showingProfilePubkey = $0 },
            // No zap bolt on short reply lines (Logen 11-17); the main post
            // and full replies keep theirs.
            onTap: { openReply(note.id, proxy) }
        )
        return VStack(spacing: 0) {
            line
                .threadRow(note.id, in: rowFrames)
        }
        .transition(.threadRow)
    }

    private func fullRepliesList(_ currentReplies: [FeedNote], pool: [FeedNote], mutedRowId: String?, proxy: ScrollViewProxy) -> some View {
        // Lazy: the push used to build and measure every reply before its
        // first frame (about 17 ms a row on a sim), so a busy thread held
        // the tap for half a second. Now only the replies on screen are built.
        LazyVStack(alignment: .leading, spacing: isCarded ? 12 : 0) {
                ForEach(currentReplies) { reply in
                    ThreadedReplyNode(
                        reply: reply,
                        allNotes: pool,
                        depth: 1,
                        onReply: { target in
                            composeContext = ComposeContext(replyTo: target, quoteTo: nil)
                        },
                        onQuote: { target in
                            composeContext = ComposeContext(replyTo: nil, quoteTo: feedService.quoteTarget(for: target))
                        },
                        onProfile: { pubkey in
                            showingProfilePubkey = pubkey
                        },
                        onMedia: { url, urls in
                            showingMediaUrl = IdentifiableURL(url: url, allURLs: urls)
                        },
                        focusedNoteId: focusedNoteId,
                        rowFrames: rowFrames,
                        onPick: { openReply($0, proxy) },
                        mutedRowId: mutedRowId,
                        onShowMuted: { showsMuted = true },
                        perNoteReactions: perNoteReactions,
                        perNoteReposts: perNoteReposts,
                        perNoteZaps: perNoteZaps
                    )
                    .padding(.horizontal, isCarded ? 16 : 0)
                    .transition(.threadRow)
                }
        }
        .transition(.threadRow)
    }
    
    @ViewBuilder
    private func mediaCarousel(urls: [URL]) -> some View {
        if urls.isEmpty {
            EmptyView()
        } else if urls.count == 1 {
            FeedMediaView(
                url: urls[0],
                onTap: { showingMediaUrl = IdentifiableURL(url: urls[0], allURLs: urls) },
                maxHeight: 400,
                isThumbnail: false
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        } else {
            MediaPagerView(items: urls) { url in
                FeedMediaView(
                    url: url,
                    onTap: { showingMediaUrl = IdentifiableURL(url: url, allURLs: urls) },
                    maxHeight: 400,
                    isThumbnail: false
                )
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                #if os(iOS)
                .transition(.opacity.animation(Motion.media))
                #endif
            }
            .frame(height: 400)
            .padding(.top, 4)
        }
    }

    private func actionButton(icon: String, color: Color = .secondary, count: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.appSystem(size: 14, weight: .medium))
                    .foregroundColor(color)
                if let count = count, count > 0 {
                    Text("\(count)")
                        .font(.appSystem(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(color)
                }
            }
            .frame(height: 32)
            .padding(.horizontal, (count ?? 0) > 0 ? 10 : 0)
            .frame(minWidth: 32)
            .background(color.opacity(color == .secondary ? 0.1 : 0.15))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
