import SwiftUI

/// Engagement counts shown beneath a condensed line. Zero fields simply don't
/// draw, so a caller that has no data can pass `.none`.
struct CondensedEngagement: Equatable {
    var reactions: Int = 0
    var reposts: Int = 0
    var zaps: Int = 0
    var topEmoji: String? = nil

    static let none = CondensedEngagement()

    var isEmpty: Bool { reactions == 0 && reposts == 0 && zaps == 0 }
}

/// The single condensed representation of a note.
///
/// The feed's threaded layout draws through here, and so does the thread
/// view's condensed mode, so the surfaces cannot disagree about how dense
/// "condensed" is. In the thread view only the conversation
/// around the note goes condensed: the note you are reading stays full size
/// with its action bar, so a reply is one tap from wherever you landed.
///
/// Equatable, and drawn `.equatable()` by the feed: the feed redraws whenever
/// any profile arrives, including the authors a profile sheet over it is
/// fetching, and the closures below can't be compared, so without this every
/// line under the sheet redrew on each one. Its settings and quick menu still
/// redraw it through `configService` and its own state.
struct CondensedNoteLine: View, Equatable {
    let note: FeedNote
    let profile: FeedProfile?
    /// The author to credit when it isn't `note.pubkey` — a bare kind-6 repost
    /// shows the original author, not the reposter.
    var displayPubkey: String? = nil
    /// The note a bare repost carries, when the caller has it, so the line can
    /// mark what kind of post it is showing (an article, a highlight).
    var original: FeedNote? = nil
    /// Who brought a repost into the feed, drawn as the full post's
    /// "X reposted" line. nil keeps only the repost mark in the header.
    var reposterName: String? = nil

    /// 0 is a root or standalone note; each step indents under a thread rail.
    var depth: Int = 0
    /// Draws the purple selection treatment — the focused note in a thread card.
    var isFocused: Bool = false
    /// Replies in this thread directly under this note.
    var replyCount: Int = 0
    /// Text to show instead of `note.content` — an article's title, or the
    /// original note's body behind an empty repost.
    var contentOverride: String? = nil
    /// When the shown note was written, if not `note.createdAt` — a repost
    /// shows its original's time, not the moment it was reposted.
    var postedAt: Date? = nil
    /// Media for the thumbnail. Callers resolve reposts before passing it.
    var mediaURLs: [URL] = []
    var engagement: CondensedEngagement = .none
    var showsMediaThumbnail: Bool = true
    /// A Translate button under the text for posts in another language.
    var showsTranslate: Bool = false
    /// Notes this one quotes, drawn under it as the expanded feed draws them.
    /// Resolved by the caller (`CondensedQuote.resolve`) so a quote that
    /// arrives later changes the line and redraws it.
    var quotes: [CondensedQuote] = []
    /// Asks for a quoted note that hasn't arrived yet.
    var onMissingQuote: ((String) -> Void)? = nil

    var onProfile: ((String) -> Void)? = nil
    var onTap: (() -> Void)? = nil

    /// Everything the line draws. The closures are left out: callers build
    /// them from the note and the screen's own state, so an equal line's old
    /// ones act the same. Whether there is a tap still counts, for VoiceOver.
    static func == (lhs: CondensedNoteLine, rhs: CondensedNoteLine) -> Bool {
        lhs.note == rhs.note && lhs.profile == rhs.profile && lhs.displayPubkey == rhs.displayPubkey
            && lhs.original == rhs.original && lhs.reposterName == rhs.reposterName
            && lhs.depth == rhs.depth && lhs.isFocused == rhs.isFocused
            && lhs.replyCount == rhs.replyCount && lhs.contentOverride == rhs.contentOverride
            && lhs.postedAt == rhs.postedAt && lhs.mediaURLs == rhs.mediaURLs
            && lhs.engagement == rhs.engagement && lhs.showsMediaThumbnail == rhs.showsMediaThumbnail
            && lhs.showsTranslate == rhs.showsTranslate && lhs.quotes == rhs.quotes
            && (lhs.onTap == nil) == (rhs.onTap == nil)
    }

    @EnvironmentObject private var configService: ConfigService
    /// The profile picture's quick menu, as on a full post.
    @State private var showingUserMenu = false
    @State private var menuExpanded = false
    @State private var showingTrustWeb = false

    private var isOLED: Bool { configService.config.useOLED }
    private var isRoot: Bool { depth == 0 }

    /// The root anchors the line; replies step in under it. Capped by the
    /// grouper so a deep argument can never indent content off-screen.
    private var indentWidth: CGFloat { CondensedNoteLine.indentWidth(forDepth: depth) }

    /// One source for the indent so a line and the full row that replaces it
    /// when tapped sit on the same left edge.
    static func indentWidth(forDepth depth: Int) -> CGFloat {
        CGFloat(min(depth, FeedThreadGrouping.maxDepth)) * 14
    }

    /// The rail that ties a reply back to what it answers, drawn standalone so
    /// an expanded row can keep the same thread line a condensed one has.
    static func rail(isOLED: Bool) -> some View {
        Rectangle()
            .fill(Color.havenPurple.opacity(isOLED ? 0.35 : 0.22))
            .frame(width: 1.5)
            .padding(.trailing, 8)
            .accessibilityHidden(true)
    }

    private var avatarSize: CGFloat { CondensedNoteLine.avatarSize(forDepth: depth) }

    /// One source for the avatar size so a line and the full row that
    /// replaces it when tapped can match it exactly — opening a line adds an
    /// action bar, not a size change.
    static func avatarSize(forDepth depth: Int) -> CGFloat {
        depth == 0 ? 32 : 26
    }
    private var nameSize: CGFloat { CondensedNoteLine.nameSize(forDepth: depth) }
    private var bodySize: CGFloat { CondensedNoteLine.bodySize(forDepth: depth) }
    /// One source for the name and text sizes, so a line opened in place
    /// (`FeedNoteRow.lineDepth`) keeps them and its text does not reflow.
    static func nameSize(forDepth depth: Int) -> CGFloat { depth == 0 ? 13 : 12 }
    static func bodySize(forDepth depth: Int) -> CGFloat { depth == 0 ? 14 : 13 }
    /// From Settings (Threaded View lines): replies show one fewer line than
    /// the root.
    private var bodyLineLimit: Int {
        let range = HavenConfig.lineLimitRange
        let root = min(max(configService.config.threadedLineLimit, range.lowerBound), range.upperBound)
        return isRoot ? root : max(1, root - 1)
    }

    private var displayContent: String {
        contentOverride ?? note.content
    }

    /// Links in the body that aren't media. Read from the text shown rather
    /// than `note.linkURLs`, so a repost's override body counts its own.
    private var linkURLs: [URL] {
        let media = Set(mediaURLs.map(\.absoluteString))
        return NostrContentFormatter.httpURLs(in: displayContent)
            .filter { !media.contains($0.absoluteString) }
    }

    /// The body as plain text with no URLs: media shows as the thumbnail and
    /// links as the chip, and a raw URL would spend the line limit. Blank
    /// lines go too, for the same reason.
    private var bodyPlainText: String {
        String(bodyLinked.characters)
    }

    /// The same body with each @mention a link, so a mention opens its
    /// profile from the collapsed line (`CondensedMentionLinks`).
    private var bodyLinked: AttributedString {
        NostrContentFormatter.condensedBody(
            NostrContentFormatter.stripURLs(mediaURLs + linkURLs, from: displayContent))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if depth > 0 {
                threadRail
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 6) {
                        AvatarView(url: profile?.pictureURL, pubkey: authorPubkey, size: avatarSize)
                            .contentShape(Circle())
                            .onTapGesture { toggleUserMenu() }
                            .accessibilityLabel(Text("Profile of \(displayName)"))
                        if showingUserMenu {
                            AuthorQuickMenu(
                                pubkey: authorPubkey,
                                displayName: displayName,
                                isFollowed: FeedService.shared.followedPubkeySet.contains(authorPubkey),
                                expanded: menuExpanded,
                                onWebOfTrust: { showingTrustWeb = true },
                                dismiss: dismissUserMenu
                            )
                        }
                    }
                    // The menu is wider than a condensed photo. Pinning the column
                    // to the photo keeps the text from shifting when it opens.
                    .frame(width: avatarSize)

                    VStack(alignment: .leading, spacing: 2) {
                        headerRow
                        // Under the header, where the opened line has it too
                        // (`openFromLineLayout`), so the photo and name stay put.
                        if let reposter = note.repostedBy, let reposterName {
                            RepostedByLine(name: reposterName) { onProfile?(reposter) }
                                // The line reads as one element; its label and
                                // action below carry this for VoiceOver.
                                .accessibilityHidden(true)
                        }
                        bodyText
                        if showsTranslate {
                            NoteTranslateButton(noteID: note.id, content: contentOverride ?? note.content,
                                                kind: contentOverride == nil ? note.kind : 1)
                                .padding(.top, 2)
                        }
                        CondensedLinkChip(links: linkURLs, isOLED: isOLED)
                        engagementRow
                    }

                    Spacer(minLength: 8)

                    if showsMediaThumbnail, let firstMedia = mediaURLs.first {
                        mediaThumbnail(firstMedia)
                    }
                }
                quotedNotes
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(rowBackground)
            .overlay(rowBorder)
        }
        .padding(.leading, indentWidth)
        .contentShape(Rectangle())
        .cleanTap { onTap?() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityAddTraits(onTap == nil ? [] : .isButton)
        .accessibilityActions {
            if let reposter = note.repostedBy, let reposterName {
                Button("Open \(reposterName)'s profile") { onProfile?(reposter) }
            }
        }
        .onDisappear { showingUserMenu = false; menuExpanded = false }
        .trustWebPresentation(isPresented: $showingTrustWeb, author: authorPubkey)
    }

    // MARK: - Quick menu

    /// The photo opens the quick menu, as on a full post. Your own photo, and
    /// any photo while Fill your vault is counting, opens the profile instead.
    private func toggleUserMenu() {
        if showingUserMenu {
            dismissUserMenu()
        } else if FillYourVaultCoordinator.shared.meterShowing
                    || authorPubkey == configService.activeAccountHexPubkey {
            onProfile?(authorPubkey)
        } else {
            withAnimation(Motion.panel) {
                showingUserMenu = true
                menuExpanded = true
            }
        }
    }

    private func dismissUserMenu() {
        withAnimation(Motion.panel) {
            menuExpanded = false
            showingUserMenu = false
        }
    }

    // MARK: - Pieces

    /// Each quoted note under the text, lined up with it. Below the media
    /// thumbnail rather than beside it, so a quote keeps the line's width.
    @ViewBuilder
    private var quotedNotes: some View {
        // A group's naddr is a card that opens the group (GroupLinkCard).
        let groupLinks = GroupLinkCard.groupLinks(in: note.content)
        if !groupLinks.isEmpty {
            VStack(spacing: 6) {
                ForEach(groupLinks, id: \.ref) { GroupLinkCard(link: $0) }
            }
            .padding(.leading, avatarSize + 8)
        }
        if !quotes.isEmpty {
            VStack(spacing: 6) {
                ForEach(quotes) { quote in
                    switch quote {
                    case .loaded(let quoted):
                        // QuotedNoteView decides what a tap does, as in the
                        // expanded feed: streams play, a quote of someone you
                        // blocked does nothing.
                        QuotedNoteView(note: quoted, opensThread: true, condensedMedia: true)
                    case .loading(let id):
                        QuotedNoteSkeleton()
                            .onAppear { onMissingQuote?(id) }
                    case .unavailable(let id):
                        Text(QuoteReference.unavailableText(for: id))
                            .font(.appSystem(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.leading, avatarSize + 8)
        }
    }

    /// The vertical line that ties a reply back to what it answers.
    private var threadRail: some View {
        CondensedNoteLine.rail(isOLED: isOLED)
    }

    /// The glyph that says a line is not a plain note: an article, a recipe,
    /// a highlight or a poll. Same symbols as the feed picker and the Vault.
    static func kindMarker(for note: FeedNote) -> (symbol: String, tint: Color, label: String)? {
        switch note.kind {
        case VaultNoteScope.articleKind:
            return VaultNoteScope.isRecipe(tags: note.tags)
                ? ("fork.knife", .orange, "Recipe")
                : ("doc.richtext", .havenPurple, "Article")
        case FeedNote.highlightKind: return ("highlighter", .yellow, "Highlight")
        case NIP88Poll.kind: return ("chart.bar.xaxis", .teal, "Poll")
        default: return nil
        }
    }

    private var headerRow: some View {
        HStack(spacing: 4) {
            Text(displayName)
                .font(.appSystem(size: nameSize, weight: .semibold))
                .foregroundColor(.ink.opacity(isRoot ? 1.0 : (isOLED ? 0.92 : 0.95)))
                .lineLimit(1)
                // The name opens the profile, as on a full post; the photo
                // opens the quick menu.
                .onTapGesture { onProfile?(authorPubkey) }

            if let nip05 = profile?.nip05, !nip05.isEmpty {
                Image(systemName: "checkmark.seal.fill")
                    .font(.appSystem(size: 9))
                    .foregroundColor(Color(red: 0.2, green: 0.8, blue: 0.6))
            }
            if note.isFromNostrVault {
                NostrVaultBadge(size: 9)
            }

            Text("· \(CondensedNoteLine.relativeTime(shownDate))")
                .font(.appSystem(size: 11))
                .foregroundColor(.secondary)

            Spacer(minLength: 4)

            // A reply marker is noise inside a thread — the rail already says it.
            if FeedNote.replyMarkerSource(for: note, original: original).showsReplyMarker && depth == 0 {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.appSystem(size: 10))
                    .foregroundColor(Color.accentText.opacity(0.7))
            }
            // The "X reposted" line carries the same mark.
            if note.repostedBy != nil && reposterName == nil {
                Image(systemName: "arrow.2.squarepath")
                    .font(.appSystem(size: 10))
                    .foregroundColor(.green.opacity(0.7))
            }
            // Same glyph as the full card's Quote button.
            if !note.quotedEventIds.isEmpty {
                Image(systemName: "quote.closing")
                    .font(.appSystem(size: 10))
                    .foregroundColor(.blue.opacity(0.7))
                    .accessibilityLabel("Quote")
            }
            if let marker = CondensedNoteLine.kindMarker(for: original ?? note) {
                Image(systemName: marker.symbol)
                    .font(.appSystem(size: 10))
                    .foregroundColor(marker.tint.opacity(0.7))
                    .accessibilityLabel(marker.label)
            }
        }
    }

    @ViewBuilder
    private var bodyText: some View {
        let text = bodyLinked
        if !text.characters.isEmpty {
            Text(text)
                .font(.appSystem(size: bodySize))
                .foregroundColor(.ink.opacity(isRoot ? 1.0 : (isOLED ? 0.8 : 0.85)))
                .tint(Color.accentText)
                .lineLimit(bodyLineLimit)
                .lineSpacing(1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .morphsLineText()
                // A mention opens its profile; a tap off the link still
                // expands the line.
                .environment(\.openURL, OpenURLAction { url in
                    if url.scheme == "nostr",
                       let pubkey = QuoteReference.profilePubkey(fromBech32: String(url.absoluteString.dropFirst("nostr:".count))) {
                        onProfile?(pubkey)
                        return .handled
                    }
                    return InAppBrowser.route(url)
                })
        }
    }

    static func domain(of url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    @ViewBuilder
    private var engagementRow: some View {
        if !engagement.isEmpty {
            HStack(spacing: 6) {
                if engagement.reactions > 0 {
                    countChip(
                        symbol: .emoji(engagement.topEmoji ?? "❤️"),
                        count: engagement.reactions,
                        tint: .secondary
                    )
                }
                if engagement.zaps > 0 {
                    countChip(symbol: .system("bolt.fill"), count: engagement.zaps, tint: Color.havenZapGold)
                }
                if engagement.reposts > 0 {
                    countChip(symbol: .system("arrow.2.squarepath"), count: engagement.reposts, tint: .green)
                }
            }
            .padding(.top, 2)
        }
    }

    private enum ChipSymbol {
        case emoji(String)
        case system(String)
    }

    private func countChip(symbol: ChipSymbol, count: Int, tint: Color) -> some View {
        HStack(spacing: 2) {
            switch symbol {
            case .emoji(let value):
                Text(value).font(.appSystem(size: 9))
            case .system(let name):
                Image(systemName: name)
                    .font(.appSystem(size: 8, weight: .bold))
                    .foregroundColor(tint)
            }
            Text("\(count)")
                .font(.appSystem(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
        }
    }

    private func mediaThumbnail(_ url: URL) -> some View {
        CondensedMediaThumbnail(url: url, count: mediaURLs.count, size: isRoot ? 80 : 56,
                                author: note.pubkey, tags: note.tags, growsIntoPost: true)
    }

    // MARK: - Chrome

    @ViewBuilder
    private var rowBackground: some View {
        // Inside a thread card the rows share one surface; only the focused
        // line is tinted, so the conversation reads as a block instead of a
        // stack of boxes. A tap draws no box (Logen 12-14): it opens at once.
        RoundedRectangle(cornerRadius: 8)
            .fill(isFocused ? Color.havenPurple.opacity(isOLED ? 0.10 : 0.12) : Color.clear)
    }

    @ViewBuilder
    private var rowBorder: some View {
        if isFocused {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.havenPurple.opacity(isOLED ? 0.6 : 0.4), lineWidth: 1.5)
        }
    }

    // MARK: - Text

    private var authorPubkey: String { displayPubkey ?? note.pubkey }

    private var shownDate: Date { postedAt ?? note.originalCreatedAt ?? note.createdAt }

    private var displayName: String {
        profile?.shownName ?? CondensedNoteLine.shortKey(authorPubkey)
    }

    private var accessibilityLabel: String {
        var parts = [displayName, CondensedNoteLine.relativeTime(shownDate)]
        if note.repostedBy != nil, let reposterName { parts.append("\(reposterName) reposted") }
        if depth > 0 { parts.append("reply, level \(depth)") }
        let text = bodyPlainText
        if !text.isEmpty {
            parts.append(text)
        }
        for quote in quotes {
            if case .loaded(let quoted) = quote {
                parts.append("quoting " + CleanMode.shown(NostrContentFormatter.resolveMentionsPlainText(quoted.content)))
            }
        }
        if replyCount > 0 {
            parts.append("\(replyCount) \(replyCount == 1 ? "reply" : "replies")")
        }
        if !mediaURLs.isEmpty {
            parts.append(mediaURLs.count == 1 ? "1 attachment" : "\(mediaURLs.count) attachments")
        }
        let links = linkURLs
        if !links.isEmpty {
            parts.append(links.count == 1 ? "link to \(CondensedNoteLine.domain(of: links[0]))" : "\(links.count) links")
        }
        return parts.joined(separator: ", ")
    }

    static func shortKey(_ key: String) -> String {
        guard key.count >= 12 else { return key }
        return "npub…" + String(key.suffix(6))
    }

    static func relativeTime(_ date: Date) -> String {
        let diff = Date().timeIntervalSince(date)
        switch diff {
        case ..<60:         return "now"
        case ..<3600:       return "\(Int(diff / 60))m"
        case ..<86400:      return "\(Int(diff / 3600))h"
        case ..<604800:     return "\(Int(diff / 86400))d"
        default:
            let fmt = DateFormatter()
            fmt.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
                ? "MMM d" : "MMM d, yyyy"
            return fmt.string(from: date)
        }
    }
}

/// One quoted note under a condensed line: the note once it has arrived, a
/// placeholder while it is fetched, or a plain notice when no relay has it.
enum CondensedQuote: Equatable, Identifiable {
    case loaded(FeedNote)
    case loading(String)
    case unavailable(String)

    var id: String {
        switch self {
        case .loaded(let note): return note.id
        case .loading(let id), .unavailable(let id): return id
        }
    }

    /// The quotes `note` makes, each as far along as the feed has it. A bare
    /// repost passes the note it carries, whose quotes are the ones shown.
    static func resolve(for note: FeedNote, find: (String) -> FeedNote?,
                        unavailable: Set<String>) -> [CondensedQuote] {
        // Unique ids for the ForEach (crash review R2).
        var seen = Set<String>()
        return note.quotedEventIds.filter { !GroupLinkCard.isGroupQuote($0) && seen.insert($0).inserted }.map { id in
            if let quoted = find(id) { return .loaded(quoted) }
            return unavailable.contains(id) ? .unavailable(id) : .loading(id)
        }
    }
}

/// The card a condensed conversation sits in — one surface for the whole
/// thread, so replies read as a block instead of a stack of boxes.
struct ThreadCardBackground: ViewModifier {
    var isOLED: Bool = ConfigService.shared.config.useOLED
    /// Carded / Uncarded (Settings › Appearance › Posts).
    @AppStorage(PostStyle.storageKey) private var postStyleSetting = PostStyle.carded.rawValue

    func body(content: Content) -> some View {
        if PostStyle(setting: postStyleSetting).isCarded {
            card(content)
        } else {
            // Uncarded: the lines sit flat, edge to edge; the list draws
            // the seam line between conversations.
            content
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
        }
    }

    private func card(_ content: Content) -> some View {
        content
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(
                ZStack {
                    Color.platformSecondaryGroupedBackground
                    Color.havenPurple.opacity(0.015)
                }
            )
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        Color.cardLine(isOLED ? 0.30 : 0.15),
                        lineWidth: isOLED ? 1.0 : 0.5
                    )
            )
    }
}

extension View {
    /// Wrap a run of `CondensedNoteLine`s as a single conversation card.
    func threadCard() -> some View {
        modifier(ThreadCardBackground())
    }
}

// MARK: - Nostr Vault badge

extension NostrVaultBadge {
    /// Sent from Nostr Vault on any platform: the `client` tag every
    /// Nostr Vault note carries ("Nostr Vault on iOS", "… on Android", …).
    /// The one rule for the feed (`FeedNote`) and the Relay tab (`NostrEvent`).
    static func isSender(of tags: [[String]]) -> Bool {
        tags.contains { $0.count > 1 && $0[0] == "client" && $0[1].hasPrefix("Nostr Vault") }
    }
}

extension FeedNote {
    var isFromNostrVault: Bool { NostrVaultBadge.isSender(of: tags) }
}

extension NostrEvent {
    var isFromNostrVault: Bool { NostrVaultBadge.isSender(of: tags) }
}

/// A tiny vault doorway, the app icon's shape, beside the author's name on
/// posts sent from Nostr Vault. Drawn rather than the icon image: the icon
/// is dark and turns into a blob at name size.
/// Settings → Appearance → "Hide Nostr Vault logo on posts" hides it
/// everywhere (`HavenConfig.hideNostrVaultBadge`, off by default).
struct NostrVaultBadge: View {
    var size: CGFloat = 11
    @ObservedObject private var configService = ConfigService.shared

    /// The logo is always Nostr Vault orange, whatever accent the person
    /// picked (the app's own ramp: E67326 / FA9447 in Dark, C2571A / E67326
    /// in Light).
    private static let orange = AppTheme.orange.primaryColor
    private static let orangeLight = AppTheme.orange.lightColor

    var body: some View {
        if !configService.config.hideNostrVaultBadge { mark }
    }

    private var mark: some View {
        ZStack(alignment: .bottom) {
            // Lit from the keyhole, like the icon's doorway.
            VaultDoorway()
                .fill(RadialGradient(
                    colors: [Self.orange.opacity(0.55), Self.orange.opacity(0)],
                    center: UnitPoint(x: 0.5, y: 0.72), startRadius: 0, endRadius: size * 0.6
                ))
            // Lighter along the top edge for a little depth.
            VaultDoorway()
                .stroke(LinearGradient(colors: [Self.orangeLight, Self.orange],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: max(1, size * 0.12))
            Circle()
                .fill(Self.orangeLight)
                .frame(width: size * 0.26, height: size * 0.26)
                .shadow(color: Self.orange, radius: size * 0.2)
                .padding(.bottom, size * 0.2)
        }
        .frame(width: size * 0.78, height: size)
        // Soft glow: a tight bright ring plus a wider haze.
        .shadow(color: Self.orange.opacity(0.9), radius: size * 0.12)
        .shadow(color: Self.orange.opacity(0.6), radius: size * 0.35)
        .accessibilityLabel("Sent from Nostr Vault")
    }
}

/// An arch: straight sides, a half-circle top, closed along the base.
private struct VaultDoorway: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.width / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.midX, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// The photo at the right of a condensed line, whole and at its own shape
/// inside a `size` square (no crop: Logen 11-01), with a +N badge when the
/// note carries more than one. A quoted note on a condensed line uses the same
/// thumbnail, so a quote's photo gets no bigger treatment than the note's own.
struct CondensedMediaThumbnail: View {
    let url: URL
    let count: Int
    var size: CGFloat = 56
    let author: String
    let tags: [[String]]
    /// The line's own picture, which its post's grows out of (`OpenMorph`);
    /// not a quoted note's.
    var growsIntoPost = false

    var body: some View {
        if growsIntoPost { square(picture.morphsLinePicture()) } else { square(picture) }
    }

    private var picture: some View {
        FeedMediaView(url: url, isThumbnail: true, animatesThumbnail: true, thumbnailFits: true)
            .meshMediaNote(author: author, tags: tags)
            .overlay(alignment: .bottomTrailing) {
                if count > 1 {
                    Text("+\(count - 1)")
                        .font(.appSystem(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.7))
                        .clipShape(Capsule())
                        .padding(4)
                }
            }
    }

    /// The square keeps the text column the same width on every line; the
    /// picture sits in its top right corner.
    private func square(_ picture: some View) -> some View {
        picture
            .frame(width: size, height: size, alignment: .topTrailing)
            .accessibilityHidden(true)
    }
}
