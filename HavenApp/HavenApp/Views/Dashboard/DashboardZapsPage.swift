import SwiftUI

/// What a tap on the zaps pill opens, inside the dashboard: the last 24
/// hours' zaps on one side, newest first, with a way on to the Vault's list.
struct DashboardZapsPage: View {
    @State var side: DashboardZapsSideChoice
    let onOpenNote: (String) -> Void
    let onOpenProfile: (String) -> Void
    /// Opens Vault › Zaps on Received or Given.
    let onSeeAll: (DashboardZapsSideChoice) -> Void
    let onRetry: () -> Void

    @ObservedObject private var store = DashboardZapsStore.shared
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var config = ConfigService.shared
    @Environment(\.colorScheme) private var scheme

    private var state: DashboardZapSide { side == .received ? store.received : store.sent }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 4) {
                    segment(.received)
                    segment(.sent)
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.platformCardBackground))

                if state.zaps.isEmpty {
                    Text(emptyLine)
                        .font(.appFootnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 14)
                        .background(cardBackground)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(state.zaps.enumerated()), id: \.element.id) { index, zap in
                            if index > 0 { Divider() }
                            row(zap)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(cardBackground)
                }

                Button { onSeeAll(side) } label: {
                    Text("See all in your Vault")
                        .font(.appSubheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Capsule().fill(Color.platformTertiaryGroupedBackground))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Text(side == .received
                     ? "Zaps only. Other payments into your wallet aren’t counted."
                     : "Zaps only, without fees. Other payments from your wallet aren’t counted. Zaps you sent from another app show up when they left a public receipt.")
                    .font(.appFootnote)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(16)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .refreshable { onRetry() }
        .navigationTitle("Zaps")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Zaps").font(.appHeadline)
                    Text("Last 24 hours, in sats").font(.appCaption).foregroundColor(.secondary)
                }
            }
        }
    }

    private var emptyLine: String {
        switch state {
        case .loading: return "Checking the last 24 hours…"
        case .couldntCheck: return "Couldn’t check the last 24 hours. Pull down to try again."
        case .known:
            return (side == .received ? "Nobody has zapped you" : "You haven’t zapped anyone") + " in the last 24 hours."
        }
    }

    private func segment(_ choice: DashboardZapsSideChoice) -> some View {
        let state = choice == .received ? store.received : store.sent
        return Button { side = choice } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: choice.symbol).font(.appFootnote.weight(.semibold)).foregroundColor(choice.tint(scheme))
                    Text(state.sats.map { $0.formatted(.number) } ?? "–")
                        .font(.appTitle3.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Text(choice == .received ? "zapped to you" : "you zapped")
                    .font(.appFootnote)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 11)
                .fill(side == choice ? Color.platformTertiaryGroupedBackground : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DashboardZapsCard.spoken(choice, state))
        .accessibilityAddTraits(side == choice ? .isSelected : [])
    }

    /// Who to name on a row: nobody for an anonymous zap, and "Someone you
    /// blocked", without their words, for a zap from someone you blocked.
    private func shown(_ zap: DashboardZap) -> (person: String?, name: String?, zap: DashboardZap) {
        guard side == .received, let person = zap.person else { return (zap.person, nil, zap) }
        if config.activeAccountBlockedHexPubkeys.contains(person) {
            return (nil, "Someone you blocked", DashboardZap(key: zap.key, sats: zap.sats, at: zap.at))
        }
        // Words from outside your web stay out, as in the Vault's list.
        let owner = config.activeAccountHexPubkey
        if ContentFilter.isOutside(author: person, owner: owner, whitelist: config.whitelistedHexPubkeys,
                                   trusted: FeedService.shared.trustedPubkeys(for: owner)) {
            var quiet = zap
            quiet.comment = nil
            return (person, nil, quiet)
        }
        return (person, nil, zap)
    }

    private func row(_ original: DashboardZap) -> some View {
        let (person, fixedName, zap) = shown(original)
        return Button {
            if fixedName != nil { return }
            if let post = zap.postId { onOpenNote(post) } else if let person { onOpenProfile(person) }
        } label: {
            HStack(spacing: 10) {
                if let person {
                    AvatarView(url: nostr.profiles[person]?.pictureURL, pubkey: person, size: 36)
                } else {
                    Image(systemName: side == .received ? "person.fill" : "bolt.fill")
                        .font(.appSubheadline)
                        .foregroundColor(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.platformTertiaryGroupedBackground))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(fixedName ?? person.map(name) ?? (side == .received ? "Anonymous zap" : "A zap you sent"))
                        .font(.appSubheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(Self.detail(zap, side: side, now: Date()))
                        .font(.appFootnote)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(zap.sats.formatted(.number))
                    .font(.appSubheadline.weight(.semibold).monospacedDigit())
                    .foregroundColor(.primary)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    /// "12 min ago · on a post".
    static func detail(_ zap: DashboardZap, side: DashboardZapsSideChoice, now: Date) -> String {
        let minutes = max(0, (Int(now.timeIntervalSince1970) - zap.at) / 60)
        let hours = minutes / 60
        let ago = minutes < 1 ? "just now" : hours < 1 ? "\(minutes) min ago" : "\(hours) \(hours == 1 ? "hour" : "hours") ago"
        if let comment = zap.comment, !comment.isEmpty { return "\(ago) · “\(comment)”" }
        if zap.postId != nil { return "\(ago) · on a post" }
        if zap.person == nil { return ago }
        return "\(ago) · on \(side == .received ? "your" : "their") profile"
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.platformCardBackground)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.platformCardBorder, lineWidth: 1))
    }

    private func name(_ pubkey: String) -> String {
        let profile = nostr.profiles[pubkey]
        if let n = profile?.displayName, !n.isEmpty { return n }
        if let n = profile?.name, !n.isEmpty { return n }
        return String(pubkey.prefix(8)) + "…"
    }
}
