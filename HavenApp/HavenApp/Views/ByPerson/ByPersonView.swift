import SwiftUI

/// The By person feed: people you follow who posted, newest activity first,
/// with how many notes are new since you last opened them. Tap a person to
/// read just their notes from the same data, which marks them seen.
/// Rules: Models/ByPersonFeed.swift. Android twin: ByPersonFeed.kt.
struct ByPersonView<Row: View, Card: View>: View {
    /// Draws one post the way the main feed does (navigation, actions).
    let row: (FeedNote) -> Row
    /// Following's conversation cards when its threaded view is on, else nil.
    let threads: [FeedThread<FeedNote>]?
    /// Draws one conversation card the way the threaded timeline does.
    let card: (FeedThread<FeedNote>) -> Card
    let onProfile: (String) -> Void
    /// False while something covers the view (a note pushed on top).
    let onScreen: Bool
    /// Scrolls the enclosing feed ScrollView.
    let scrollTo: (ByPersonScroll) -> Void

    @ObservedObject private var store = ByPersonStore.shared
    @ObservedObject private var feedService = FeedService.shared
    @ObservedObject private var nostrService = NostrService.shared
    @ObservedObject private var configService = ConfigService.shared
    /// Where each row sits on screen, so Back can put it there again.
    @State private var spots = ByPersonRowSpots()

    init(onScreen: Bool, threads: [FeedThread<FeedNote>]?, onProfile: @escaping (String) -> Void,
         scrollTo: @escaping (ByPersonScroll) -> Void,
         @ViewBuilder row: @escaping (FeedNote) -> Row,
         @ViewBuilder card: @escaping (FeedThread<FeedNote>) -> Card) {
        self.onScreen = onScreen
        self.threads = threads
        self.onProfile = onProfile
        self.scrollTo = scrollTo
        self.row = row
        self.card = card
    }

    /// Notes hidden only by a muted word stay out of the person summaries:
    /// a summary would show their text. Answers under one go with it.
    private var notes: [FeedNote] {
        let wordMuted = feedService.mutedWordNoteIds
        let folded = feedService.mutedThreadFold.threads
        return wordMuted.isEmpty && folded.isEmpty ? feedService.filteredNotes
            : feedService.filteredNotes.filter { !wordMuted.contains($0.id) && folded[$0.id] == nil }
    }

    private var rows: [ByPersonRow] {
        store.rowsMemo.rows(notes: notes, follows: feedService.followedPubkeys,
                            me: configService.activeAccountHexPubkey, lastSeen: store.seen)
    }

    var body: some View {
        Group {
            if let pubkey = store.openPubkey {
                let personNotes = ByPersonFeed.notes(of: pubkey, in: notes)
                ByPersonNotesView(pubkey: pubkey, notes: personNotes,
                                  threads: threads.map { ByPersonThreads.threads(holding: Set(personNotes.map(\.id)), in: $0) },
                                  profile: nostrService.profiles[pubkey], row: row, card: card,
                                  onBack: { store.openPubkey = nil },
                                  onProfile: { onProfile(pubkey) },
                                  onNotesChanged: { markSeenIfShown(pubkey) })
                    .modifier(ByPersonSwipeBack(onBack: { store.openPubkey = nil }))
            } else {
                list
            }
        }
        .padding(.vertical, 8)
        .onChange(of: store.openPubkey) { old, new in
            let target = ByPersonScroll.target(from: old, to: new, anchorY: spots.opened)
            scrollTo(target)
        }
        // Back from a note pushed on top: what arrived meanwhile is now in view.
        .onChange(of: onScreen) { _, shown in
            if shown, let pubkey = store.openPubkey { markSeenIfShown(pubkey) }
        }
    }

    private func markSeenIfShown(_ pubkey: String) {
        guard ByPersonSeenGate.marksSeen(personOpen: store.openPubkey == pubkey, onScreen: onScreen) else { return }
        store.markSeen(pubkey, notes: notes)
    }

    @ViewBuilder private var list: some View {
        let rows = rows
        if rows.isEmpty {
            VStack(spacing: 12) {
                if feedService.isLoadingFeed {
                    ProgressView().controlSize(.large).tint(Color.havenPurple)
                } else {
                    Image(systemName: "person.crop.rectangle.stack")
                        .font(.appSystem(size: 40))
                        .foregroundColor(.secondary)
                    Text("No posts from people you follow yet")
                        .font(.appSystem(size: 17, weight: .semibold))
                    Text("People show here once their posts reach your Following feed.")
                        .font(.appSystem(size: 14))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 32)
            .padding(.vertical, 60)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(rows) { item in
                    Button {
                        // Frozen now: the rows report new spots as they come back.
                        spots.opened = spots.anchorY[item.pubkey]
                        store.open(item.pubkey, notes: notes)
                    } label: {
                        ByPersonRowView(row: item, profile: nostrService.profiles[item.pubkey])
                    }
                    .buttonStyle(.plain)
                    .id(ByPersonScroll.anchorId(for: item.pubkey))
                    .onGeometryChange(for: Double?.self) { geo in
                        // The scroll view's visible rect in the row's own
                        // space: its origin is minus the row's on-screen top.
                        guard let view = geo.bounds(of: .scrollView) else { return nil }
                        return ByPersonScroll.anchorY(rowTop: -view.minY, rowHeight: geo.size.height,
                                                      viewport: view.height)
                    } action: { spots.anchorY[item.pubkey] = $0 }
                    .onAppear { nostrService.fetchMissingProfiles(for: [item.pubkey]) }
                    Divider().padding(.leading, 76)
                }
            }
        }
    }
}

/// Each row's last scroll anchor (`ByPersonScroll.anchorY`). A class, so
/// the writes during scrolling redraw nothing.
final class ByPersonRowSpots {
    var anchorY: [String: Double] = [:]
    /// The tapped row's spot when it was opened.
    var opened: Double?
}

/// One person: avatar, name, new count and the latest note's first line.
struct ByPersonRowView: View {
    let row: ByPersonRow
    let profile: FeedProfile?

    private var name: String { profile?.bestName ?? ("npub…" + String(row.pubkey.suffix(6))) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(url: profile?.pictureURL, pubkey: row.pubkey, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.appSystem(size: 16, weight: row.newCount > 0 ? .bold : .semibold))
                        .foregroundColor(.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(CondensedNoteLine.relativeTime(row.latestAt))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text(ByPersonFeed.preview(row.latest))
                        .font(.appSystem(size: 14))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if row.newCount > 0 {
                        Text("\(row.newCount)")
                            .font(.appSystem(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.havenPurple))
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.newCount > 0 ? "\(name), \(row.newCount) new" : name)
        .accessibilityIdentifier("byPerson.row")
    }
}
