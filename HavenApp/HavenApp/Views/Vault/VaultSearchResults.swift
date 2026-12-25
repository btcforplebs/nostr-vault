import SwiftUI

/// What the Vault's search found, in place of the Vault's list while the bar
/// is open: a row of section chips, then People, Notes, Articles, Media,
/// Hashtags and Links. "All" shows the first few of each; a chip shows that
/// section whole. Only your own stuff (`VaultOwnStuff`), from every account
/// signed in on this device; with more than one, each note says whose.
struct VaultSearchResults: View {
    @ObservedObject var model: VaultSearchModel
    let onProfile: (String) -> Void
    /// The account in use, lowercased hex.
    let activeAccount: String
    /// The Mac opens a note by tap; iOS rows are navigation links.
    let onNote: (FeedNote) -> Void

    @State private var section: VaultSearchLogic.Section?
    @Environment(\.openURL) private var openURL

    /// Rows per section under "All".
    private static let preview = 5
    /// Rows in one section. The relay walk keeps every match; this keeps a
    /// common word from building thousands of rows.
    private static let sectionCap = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.status {
            case .idle:
                message(icon: "magnifyingglass",
                        title: "Search your Vault",
                        detail: "Your posts and replies, and what you reposted, liked or bookmarked.")
            case .searching where model.results.isEmpty:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Searching your Vault…")
                        .font(.appSystem(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            case .done, .cutShort, .inMemory:
                if let caveat {
                    caveatLine(caveat)
                }
                if model.results.isEmpty, model.isFetchingOlder {
                    message(icon: "clock.arrow.circlepath",
                            title: "Nothing found so far",
                            detail: "Still fetching old notes you liked, reposted or bookmarked.")
                } else if model.results.isEmpty {
                    message(icon: "doc.text.magnifyingglass",
                            title: "Nothing of yours matches",
                            detail: "“\(model.resultsQuery)”")
                } else {
                    chips
                    sections
                    if model.isFetchingOlder {
                        stillReading("Fetching old notes you liked, reposted or bookmarked…")
                    }
                }
            case .searching:
                chips
                sections
                if model.isReadingTheRest {
                    stillReading("Reading your likes, reposts and bookmarks…")
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.resultsQuery) { _, _ in section = nil }
    }

    private func stillReading(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    /// Why these results may not be everything, when they may not.
    private var caveat: (icon: String, text: String)? {
        switch model.status {
        case .cutShort:
            return ("clock.badge.exclamationmark",
                    "The search ran out of time, so older items may be missing.")
        case .inMemory:
            return ("antenna.radiowaves.left.and.right.slash",
                    "Your Vault's relay is still starting, so this covers only what's loaded. Search again in a moment for everything.")
        default:
            return nil
        }
    }

    private func caveatLine(_ caveat: (icon: String, text: String)) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: caveat.icon)
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.orange)
            Text(caveat.text)
                .font(.appSystem(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Chips

    private var visibleSections: [VaultSearchLogic.Section] {
        VaultSearchLogic.Section.allCases.filter { model.results.count($0) > 0 }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                SearchChip(title: "All", symbol: "square.stack", isOn: section == nil) { section = nil }
                ForEach(visibleSections, id: \.self) { s in
                    SearchChip(title: s.title, symbol: s.symbol, count: model.results.count(s), isOn: section == s) {
                        section = s
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .animation(Motion.toggle, value: section)
    }

    // MARK: - Sections

    @ViewBuilder
    private var sections: some View {
        let shown = section.map { [$0] } ?? visibleSections
        LazyVStack(alignment: .leading, spacing: 24) {
            ForEach(shown, id: \.self) { s in
                sectionView(s, limit: section == nil ? Self.preview : Self.sectionCap)
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ s: VaultSearchLogic.Section, limit: Int) -> some View {
        let total = model.results.count(s)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(s.title)
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if total > limit, section == nil {
                    Button("See all \(total.formatted())") { section = s }
                        .font(.appSystem(size: 13, weight: .semibold))
                        .foregroundColor(.accentText)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            switch s {
            case .people:
                ForEach(model.results.people.prefix(limit), id: \.pubkey) { profile in
                    ProfileResultRow(profile: profile)
                        .onTapGesture { onProfile(profile.pubkey) }
                        .accessibilityAddTraits(.isButton)
                }
            case .notes, .articles, .media:
                ForEach(model.results.notes(in: s).prefix(limit)) { note in
                    noteRow(note)
                }
            case .hashtags:
                ForEach(model.results.hashtags.prefix(limit), id: \.self) { tag in
                    hashtagRow(tag)
                }
            case .links:
                ForEach(model.results.links.prefix(limit), id: \.url) { link in
                    linkRow(link)
                }
            }

            if section != nil, total > limit {
                Text("Showing the first \(limit.formatted()) of \(total.formatted())")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func noteRow(_ note: FeedNote) -> some View {
        let event = NostrEvent(id: note.id, pubkey: note.pubkey,
                               created_at: Int64(note.createdAt.timeIntervalSince1970),
                               kind: note.kind, tags: note.tags, content: note.content, sig: "")
        // Every platform opens through the Vault's openNote (onNote): one
        // push path, never a NavigationLink that can fail to activate.
        let accounts = model.results.accounts[note.id] ?? []
        VStack(alignment: .leading, spacing: 6) {
            if model.coversSeveralAccounts { VaultSearchAccountTag(accounts: accounts) }
            NoteRow(event: event, truncate: true, isOtherAccountRow: !accounts.contains(activeAccount))
        }
            .contentShape(Rectangle())
            .onTapGesture { onNote(note) }
            .accessibilityAddTraits(.isButton)
            // Its section stack is spaced 10.
            .postListRow(inset: 16, gap: 10)
    }

    private func hashtagRow(_ tag: String) -> some View {
        Button {
            // The hashtag's own feed, as tapping a #tag in a note opens.
            if let url = HashtagLink.url(for: tag) { openURL(url) }
        } label: {
            HStack {
                Text("#\(tag)")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.accentText)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.06))
            .cornerRadius(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func linkRow(_ link: VaultSearchLogic.Link) -> some View {
        let label = VStack(alignment: .leading, spacing: 3) {
            Text(link.title)
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(.accentText)
                .lineLimit(1)
            Text(link.url)
                .font(.appSystem(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.06))
        .cornerRadius(8)
        .contentShape(Rectangle())
        .padding(.horizontal, 16)

        // A URL that does not parse stays an inert row rather than a dead link.
        if let url = URL(string: link.url) {
            Link(destination: url) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }

    private func message(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.appSystem(size: 40, weight: .thin))
                .foregroundColor(.accentText)
            Text(title)
                .font(.appSystem(size: 17, weight: .bold))
            Text(detail)
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}
