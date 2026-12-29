import SwiftUI

// MARK: - "Vault" list

extension VaultView {

    /// The Vault tab's first list: replies, mentions, likes, zaps, reposts and
    /// follows from everyone, newest first, the way a notifications page reads.
    var activityList: some View {
        // Already filtered (All / Mentions, and likes in Zaps Only). With more
        // than one account a chip can widen it to other accounts' lines.
        let others = showsOtherAccounts
        let tagged = others ? accountLines : []
        let lines = displayActivity
        let isEmpty = others ? tagged.isEmpty : lines.isEmpty
        let isLoading = others
            ? otherAccountLoading || (currentAccountChip == .all && (nostrService.isFetching || !activityHasLoadedOnce))
            : VaultLoadingRule.showsLoading(isBooting: relayManager.isBooting, hasLoadedOnce: activityHasLoadedOnce,
                                            isFetching: nostrService.isFetching, fetchSettledOnce: vaultFetchSettled)
        return VStack(spacing: 10) {
            if !accountChips.isEmpty {
                accountChipRow
            }
            activityBody(lines: lines, tagged: tagged, others: others, isEmpty: isEmpty, isLoading: isLoading)
        }
        .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
        .onReceive(AccountUnreadStore.shared.$state.removeDuplicates().debounce(for: .seconds(1), scheduler: RunLoop.main)) { state in
            // A notification came in for an account on show: top it up. Not
            // the tap's own "seen", which only drops counts.
            if shownAccountsGotNews(state) { loadOtherAccountActivity() }
        }
    }

    @ViewBuilder
    private func activityBody(lines: [VaultActivity], tagged: [VaultAccountLine], others: Bool,
                              isEmpty: Bool, isLoading: Bool) -> some View {
        Group {
            if isEmpty && isLoading {
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.havenPurple)
                    Text(relayManager.isBooting ? relayManager.bootStatusMessage.isEmpty ? "Starting relay..." : relayManager.bootStatusMessage : "Loading your vault...")
                        .font(.appSystem(size: 18, weight: .bold, design: .default))
                        .tracking(0.3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 80)
            } else if isEmpty {
                VStack(spacing: 24) {
                    Image(systemName: VaultMode.activity.symbol)
                        .font(.appSystem(size: 48, weight: .thin))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [Color.accentText, Color.havenPurpleLight]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    VStack(spacing: 8) {
                        Text(activityFilter == .mentions ? "No mentions yet" : "Nothing new yet")
                            .font(.appSystem(size: 18, weight: .bold, design: .default))
                            .tracking(0.2)
                        Text(activityFilter == .mentions ? "Replies, mentions and quotes land here" : "Replies, likes, zaps and new followers land here")
                            .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                            .foregroundColor(.secondary)
                            .tracking(0.3)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 80)
            } else if others {
                LazyVStack(spacing: 10) {
                    ForEach(tagged) { item in
                        activityLink(item.line, accounts: item.accounts)
                            .padding(.horizontal, 16)
                            .onAppear {
                                if item.id == tagged.last?.id { loadMoreAccountLines() }
                            }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(lines) { line in
                        activityLink(line)
                            .padding(.horizontal, 16)
                            .onAppear {
                                if line.id == lines.last?.id { loadMoreActivity() }
                            }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// A line opens what it's about: the post (theirs, or yours they reacted
    /// to), the person when it's a follow or a zap on your profile, or the
    /// Followers list when several followed you that day.
    /// `accounts` is set when the list holds other accounts' lines too: the
    /// row then says whose it is (one event that tagged several of them is one
    /// row, unread if it is newer than any of their seen marks), and opening
    /// it clears their counts. With several, a tap first asks which account.
    @ViewBuilder
    private func activityLink(_ line: VaultActivity, accounts: [String] = []) -> some View {
        let account = accounts.first
        let isUnread = accounts.isEmpty
            ? VaultActivityFocus.isUnread(createdAt: line.createdAt, since: activityUnreadSince,
                                          lineId: line.id, seen: activitySeenLineIds)
            : accounts.contains {
                VaultActivityFocus.isUnread(createdAt: line.createdAt, since: accountUnreadSince($0),
                                            lineId: line.id, seen: activitySeenLineIds)
            }
        let row = VaultActivityRow(line: line, isUnread: isUnread, accounts: accounts) { url, all in
            showingMediaUrl = IdentifiableURL(url: url, allURLs: all)
        }
            .relayFocusOutline(focusedEventId == line.id)
        let isOtherAccount = account.map { $0 != followersOwnerHex.lowercased() } ?? false
        if accounts.count > 1 {
            VaultAccountPickButton(accounts: accounts, name: accountName,
                                   onPick: { openActivity(line, account: $0, accounts: accounts) }) { row }
        } else {
            singleAccountLink(line, account: account, isOtherAccount: isOtherAccount, row: row)
        }
    }

    @ViewBuilder
    private func singleAccountLink(_ line: VaultActivity, account: String?, isOtherAccount: Bool,
                                   row: some View) -> some View {
        #if os(iOS)
        if isOtherAccount {
            Button { openActivity(line, account: account) } label: { row }
                .buttonStyle(.plain)
        } else if line.openId != nil {
            row
            .contentShape(Rectangle())
            // A tap, not a Button: the row's own Buttons would die inside one
            // (NoteNavigationLink.swift). Not a NavigationLink: every Vault
            // row opens through openNote, one push path. The store is looked
            // up on the tap, not on every redraw (Vault review 2026-11-27 #2).
            .onTapGesture { openActivityNote(line) }
            .accessibilityAddTraits(.isButton)
        } else {
            Button { openActivity(line) } label: { row }
                .buttonStyle(.plain)
        }
        #else
        Button { openActivity(line, account: account) } label: { row }
            .buttonStyle(.plain)
        #endif
    }

    #if os(iOS)
    /// Opens the line's note from the store when it's there, else by id.
    private func openActivityNote(_ line: VaultActivity) {
        if let id = line.openId, let event = nostrService.events.first(where: { $0.id == id }) {
            openNote(FeedNote(id: event.id, pubkey: event.pubkey, content: event.content,
                              createdAt: event.createdAtDate, tags: event.tags, kind: event.kind))
        } else {
            openActivity(line)
        }
    }
    #endif

    /// The name the account picker shows for one of your accounts.
    private func accountName(_ hex: String) -> String {
        nostrService.profiles[hex]?.bestName ?? "npub…" + String(hex.suffix(6))
    }

    /// `account`: the account to open the line as. `accounts`: every account
    /// the line is for, all marked seen (just `account` when not given).
    private func openActivity(_ line: VaultActivity, account: String? = nil, accounts: [String] = []) {
        let isOtherAccount = account.map { $0 != followersOwnerHex.lowercased() } ?? false
        if let account {
            openedAccountLine(VaultAccountLine(accounts: accounts.isEmpty ? [account] : accounts, line: line))
        }
        // A line for another account opens as that account: switch first, so
        // a reply or like from the opened note signs with the right key.
        if let npub = VaultAccountChips.switchTarget(lineAccount: account, active: followersOwnerHex,
                                                     npubByHex: vaultAccountNpubsByHex) {
            configService.switchActiveAccount(to: npub)
            if let account { AccountSwitchFlash.shared.show(hex: account) }
        }
        if let id = line.openId {
            openNote(id)
        } else if line.kind == .follow && line.actors.count > 1 && !isOtherAccount {
            withAnimation(Motion.toggle) { viewMode = .followers }
        } else if let who = line.actors.first {
            showingProfilePubkey = who
        }
    }

    /// Shows 50 more lines, then pages older events in from the relay. With
    /// a fetch running, the ask waits for it to end (V-A13).
    func loadMoreActivity() {
        switch bottomPaging.reachedBottom(shown: displayActivity.count, cap: maxDisplayedItems,
                                          fetching: nostrService.isFetching) {
        case .showMore:
            maxDisplayedItems += 50
            scheduleUpdateDisplayData()
        case .fetchOlder:
            loadMore()
        case .wait:
            break
        }
    }

    /// A tapped notification's landing on the Vault list: its line, scrolled
    /// to, outlined and marked seen, the others left new; a tap on the line
    /// opens the post. With no line after `VaultActivityFocus.lineWaitTries`
    /// looks, the tap lands on Notes / Likes / Zaps as before.
    func focusVaultLine(_ request: RelayFocusRequest, proxy: ScrollViewProxy) {
        let author = nostrService.events.first(where: { $0.id == request.eventId })?.pubkey ?? request.author
        let outside = author.map {
            ContentFilter.isOutside(author: $0, owner: nostrService.activeHexPubkey,
                                    whitelist: configService.whitelistedHexPubkeys,
                                    trusted: FeedService.shared.relayTabTrustedPubkeys())
        } ?? false
        viewMode = .activity
        // Mentions leaves likes and zaps out; Outside your web holds the rest.
        activityFilter = outside ? .outside : .all
        let targets = Array(focusCandidates(for: request).dropFirst()) + [request.targetId].compactMap { $0 }

        focusTask?.cancel()
        let wait = VaultFocusWait(page: viewMode, account: followersOwnerHex)
        // Moved on (another page, account or note): the wait ends (V-A6).
        let holds = { wait.holds(page: viewMode, account: followersOwnerHex,
                                 openedSomething: !navigationPath.isEmpty || showingNoteId != nil) }
        focusTask = Task { @MainActor in
            for _ in 0..<VaultActivityFocus.lineWaitTries {
                if Task.isCancelled || !holds() { return }
                let lines = showsOtherAccounts ? accountLines.map(\.line) : displayActivity
                if let id = VaultActivityFocus.lineId(in: lines, type: request.type, eventId: request.eventId,
                                                      targetIds: targets) {
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(Motion.moving(Motion.scrollJump)) { proxy.scrollTo(id, anchor: .center) }
                    focusedEventId = id
                    activitySeenLineIds.insert(id)
                    try? await Task.sleep(for: .seconds(3))
                    if focusedEventId == id {
                        withAnimation(Motion.fade) { focusedEventId = nil }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if Task.isCancelled || !holds() { return }
            landOnRelayList(request, proxy: proxy)
        }
    }

    /// Called when the Vault list comes on screen or leaves it. Arriving keeps
    /// the last visit's time, so lines newer than it show as unread; both
    /// move the mark to now and empty the account's switcher count.
    func activityVisit(arriving: Bool) {
        let now = Date().timeIntervalSince1970
        // The account switcher's count for this account starts over with it.
        let last = AccountUnreadStore.shared.markVaultSeen(hex: followersOwnerHex, at: now)
        if arriving {
            // A first visit marks nothing: everything would be "new".
            activityUnreadSince = Int64(last > 0 ? last : now)
        }
    }
}

// MARK: - Row

/// One notification-style line: what happened, who did it, what it was about.
struct VaultActivityRow: View {
    let line: VaultActivity
    var isUnread = false
    /// The accounts the line is for, when the list holds more than one
    /// account's lines; empty draws the row as with one account.
    var accounts: [String] = []
    /// A tapped thumbnail: the picture, and the line's pictures to swipe.
    var onImage: ((URL, [URL]) -> Void)? = nil
    /// One fixed-height line (iPad's Live Vault column), no thumbnails.
    var compact = false
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    /// Loaded images for the line's custom emoji, by URL.
    @State private var emojiImages: [String: PlatformImage] = [:]

    private static let avatarLimit = 6
    /// Account pictures stacked on a line for several of your accounts.
    private static let accountLimit = 3

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    private var fullBody: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
                badge
                    .overlay(alignment: .bottomTrailing) {
                        if accounts.count == 1 { accountMark(accounts[0]) }
                    }
                if accounts.count > 1 { accountStack }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    avatars
                    Spacer(minLength: 4)
                    // On this line, so the answer coming in never makes the row taller.
                    ZapNotCheckedLabel(receipts: line.receipts, recipients: zapRecipients)
                    Text(timeAgo)
                        .font(.appSystem(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                    if isUnread {
                        Circle()
                            .fill(Color.havenPurple)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    }
                }
                headline
                    .fixedSize(horizontal: false, vertical: true)
                previewText
                if !line.images.isEmpty {
                    VaultActivityThumbnails(urls: line.images, tags: line.imagesTags, onTap: onImage)
                        .environment(\.meshMediaNote, line.imagesAuthor.map { MeshMediaNote(author: $0, tags: line.imagesTags) })
                }
                if let link = line.link { LinkPreviewCard(url: link) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                Color.platformSecondaryGroupedBackground
                Color.havenPurple.opacity(isUnread ? 0.06 : 0.015)
            }
        )
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    Color.havenPurple.opacity(configService.config.useOLED ? 0.30 : 0.12),
                    lineWidth: configService.config.useOLED ? 1.5 : 0.8
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12))
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread ? "New" : "")
        .checksZapReceipts(line.receipts, recipients: zapRecipients)
    }

    /// The account a zap line's receipts paid (`VaultActivity.build`).
    var zapRecipients: Set<String> { Set([line.imagesAuthor?.lowercased()].compactMap { $0 }) }

    // MARK: Pieces

    /// Whose notification this is: that account's picture on the line's
    /// icon. The name is read out, not printed on every line.
    private func accountMark(_ hex: String) -> some View {
        AvatarView(url: nostrService.profiles[hex]?.pictureURL, pubkey: hex, size: 18)
            .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
            .offset(x: 5, y: 5)
            .accessibilityLabel("For \(name(hex))")
    }

    /// One event for several of your accounts: their pictures stacked under
    /// the line's icon, up to three, then "+N".
    private var accountStack: some View {
        HStack(spacing: -8) {
            ForEach(accounts.prefix(Self.accountLimit), id: \.self) { hex in
                AvatarView(url: nostrService.profiles[hex]?.pictureURL, pubkey: hex, size: 18)
                    .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
            }
            if accounts.count > Self.accountLimit {
                Text("+\(accounts.count - Self.accountLimit)")
                    .font(.appSystem(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                    .padding(.leading, 10)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("For " + accounts.map(name).joined(separator: ", "))
    }

    var badge: some View {
        Image(systemName: style.icon)
            .font(.appSystem(size: 15, weight: .bold))
            .foregroundColor(style.color)
            .frame(width: 34, height: 34)
            .background(Circle().fill(style.color.opacity(0.15)))
            .accessibilityHidden(true)
    }

    private var avatars: some View {
        HStack(spacing: -8) {
            ForEach(line.actors.prefix(Self.avatarLimit), id: \.self) { pubkey in
                AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 30)
                    .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
            }
            if line.actors.count > Self.avatarLimit {
                Text("+\(line.actors.count - Self.avatarLimit)")
                    .font(.appSystem(size: 11, weight: .bold))
                    .foregroundColor(.secondary)
                    .padding(.leading, 14)
            }
        }
        .accessibilityHidden(true)
    }

    private var headline: some View {
        // A custom emoji reaction draws its image (NIP-30) once it has loaded.
        (Text(who).fontWeight(.bold)
            + CustomEmojiText.compose(AttributedString(" " + verb), emojis: line.customEmojis, images: emojiImages))
            .font(.appSystem(size: 15))
            .foregroundColor(.primary)
            .task(id: line.customEmojis.values.map(\.url).sorted()) {
                guard !line.customEmojis.isEmpty else { return }
                emojiImages = await CustomEmojiText.loadImages(for: line.customEmojis, fontSize: 15)
            }
    }

    /// Their words in full colour; your own post, when they only reacted to
    /// it, quieter and behind a rule, so the two never read alike.
    @ViewBuilder
    private var previewText: some View {
        let text = readablePreview
        if !text.isEmpty {
            if aboutYourPost {
                Text(text)
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Capsule().fill(style.color.opacity(0.5)).frame(width: 3)
                    }
            } else {
                Text(text)
                    .font(.appSystem(size: 15))
                    .foregroundColor(.primary)
                    .lineLimit(4)
            }
        }
    }

    // MARK: Words

    /// The preview with `nostr:` links made readable: people become @names,
    /// links to posts drop out (a one-line preview can't show them).
    var readablePreview: String {
        guard line.preview.contains("nostr:") else { return line.preview }
        return line.preview.split(separator: " ").compactMap { word -> String? in
            guard word.hasPrefix("nostr:") else { return String(word) }
            let id = String(word.dropFirst(6)).trimmingCharacters(in: .punctuationCharacters)
            if let pubkey = QuoteReference.profilePubkey(fromBech32: id) { return "@" + name(pubkey) }
            return nil
        }.joined(separator: " ")
    }

    /// Likes, reposts and plain zaps quote your post; everything else quotes them.
    private var aboutYourPost: Bool {
        switch line.kind {
        case .reaction, .repost: return true
        // Folded zaps ("zap-<post>") carry no words of their own.
        case .zap: return line.id.hasPrefix("zap-")
        default: return false
        }
    }

    private func name(_ pubkey: String) -> String {
        nostrService.profiles[pubkey]?.bestName ?? "npub…" + String(pubkey.suffix(6))
    }

    var who: String {
        let actors = line.actors
        switch actors.count {
        case 0: return "Someone"
        case 1: return name(actors[0])
        case 2: return "\(name(actors[0])) and \(name(actors[1]))"
        default: return "\(name(actors[0])) and \(actors.count - 1) others"
        }
    }

    var verb: String {
        switch line.kind {
        case .reply: return "replied to you"
        case .mention: return "mentioned you"
        case .quote: return "quoted your note"
        case .reaction:
            let emojis = reactionEmojiSummary(line.emojis, limit: 3, customShortcodes: Set(line.customEmojis.keys))
            return emojis == "❤️" ? "liked your note" : "reacted \(emojis) to your note"
        case .repost: return "reposted your note"
        case .zap:
            let sats = line.sats.formatted(.number)
            return line.openId == nil ? "zapped you \(sats) sats" : "zapped your note \(sats) sats"
        case .article: return "tagged you in an article"
        case .highlight: return "highlighted you"
        case .follow: return "followed you"
        }
    }

    var style: (icon: String, color: Color) {
        switch line.kind {
        case .reply: return ("arrowshape.turn.up.left.fill", .havenPurple)
        case .mention: return ("at", .havenPurple)
        case .quote: return ("quote.bubble.fill", .blue)
        case .reaction: return ("heart.fill", .red)
        case .repost: return ("arrow.2.squarepath", .green)
        case .zap: return ("bolt.fill", Color.havenZapGold)
        case .article: return ("doc.richtext", .havenPurple)
        case .highlight: return ("highlighter", .yellow)
        case .follow: return ("person.badge.plus", .havenPurple)
        }
    }

    var timeAgo: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(line.createdAt)), relativeTo: Date())
    }
}
