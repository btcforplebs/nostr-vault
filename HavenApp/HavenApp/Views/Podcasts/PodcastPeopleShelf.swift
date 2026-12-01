import SwiftUI

/// "Podcasters to follow": a round row of people who share, sign or host
/// shows on the page and whom you don't follow yet, like Music's Top
/// artists. Ranked by `PodcastPeopleRanking`; hidden under 2 people. Tap
/// opens the profile, which has Follow.
struct PodcastPeopleShelf: View {
    let rows: [PodcastDiscoveryRow]
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var feed = FeedService.shared
    @ObservedObject private var config = ConfigService.shared
    @State private var profileKey: IdentifiableString?

    static let size: CGFloat = 96

    var body: some View {
        let people = ranked
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PodcastSectionHeader(title: "Podcasters to follow", section: .people, count: people.count)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(people) { person in
                            PodcastPersonTile(person: person) { profileKey = IdentifiableString(id: person.pubkey) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .onAppear { fetchNames(people) }
            .onChange(of: people) { _, now in fetchNames(now) }
            .sheet(item: $profileKey) { p in
                ProfileView(pubkey: p.id, onDismiss: { profileKey = nil })
            }
        }
    }

    private var ranked: [PodcastPerson] {
        PodcastPeopleRanking.rank(PodcastPeopleRanking.shows(rows),
                                  me: config.activeAccountHexPubkey,
                                  follows: Set(feed.followedPubkeys),
                                  blocked: blocked)
    }

    /// The active account's blocks as hex keys.
    private var blocked: Set<String> {
        let c = config.config
        let active = PostingAccount.resolve(active: c.activeAccountNpub, owner: c.ownerNpub)
        return Set((c.blockedNpubsPerAccount[active] ?? []).compactMap { Bech32.decode($0)?.hexString })
    }

    private func fetchNames(_ people: [PodcastPerson]) {
        let missing = people.map(\.pubkey).filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: missing) }
    }
}

/// A round picture, the name, and how many shows they share.
private struct PodcastPersonTile: View {
    let person: PodcastPerson
    let action: () -> Void
    @ObservedObject private var nostr = NostrService.shared

    var body: some View {
        let profile = nostr.profiles[person.pubkey]
        let size = PodcastPeopleShelf.size
        Button(action: action) {
            VStack(spacing: 6) {
                AvatarView(url: profile?.pictureURL, pubkey: person.pubkey, size: size)
                Text(ProfileShareHandler.displayName(person.pubkey))
                    .font(.appSystem(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("Shares \(person.shows) show\(person.shows == 1 ? "" : "s")")
                    .font(.appSystem(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(width: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens their profile")
    }
}
