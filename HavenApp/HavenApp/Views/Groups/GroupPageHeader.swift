import SwiftUI

/// The top of a group's page: its banner (or its picture, blurred), picture,
/// name, whether anyone can join, how many are in it, its about, and who you
/// follow in it.
struct GroupPageHeader: View {
    let ref: GroupRef
    let isMember: Bool
    /// A private group you're not in: nobody in it is named.
    let isLocked: Bool
    @Binding var nameIsUnderBar: Bool
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared
    @EnvironmentObject var nostrService: NostrService

    private static let bannerHeight: CGFloat = 176
    /// Where the bar ends, from the top of the page.
    private static let barHeight: CGFloat = 60

    private var state: GroupService.GroupState? { groups.states[ref] }
    private var info: GroupInfo? { state?.info }
    private var follows: [String] {
        guard !isLocked else { return [] }
        let people = GroupPage.people(admins: nil, members: state?.members, follows: feed.followedPubkeys)
        return people.follows.map(\.pubkey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner
            VStack(alignment: .leading, spacing: 0) {
                GroupPicture(url: info?.pictureURL, size: 86)
                    // Solid under a picture-less group's tint, and a ring in the page's colour.
                    .background(Circle().fill(Color.platformWindowBackground))
                    .padding(3)
                    .background(Circle().fill(Color.platformWindowBackground))
                    .padding(.top, -46)
                Text(CleanMode.shown(groups.displayName(ref)))
                    .font(.appSystem(size: 24, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < $0.safeAreaInsets.top + Self.barHeight }
                        action: { nameIsUnderBar = $0 }
                facts.padding(.top, 6)
                if let about = info?.about, !about.isEmpty {
                    Text(CleanMode.shown(about))
                        .font(.appSystem(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 10)
                }
                if !follows.isEmpty { followsRow.padding(.top, 12) }
                if !isMember {
                    GroupMemberWebWarning(members: state?.members?.map(\.pubkey), loaded: state?.metadataLoaded == true)
                        .font(.appSystem(size: 13))
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Banner

    private var banner: some View {
        Color.havenPurple.opacity(0.25)
            .frame(height: Self.bannerHeight)
            .overlay {
                if let url = info?.bannerURL {
                    picture(url)
                } else if let url = info?.pictureURL {
                    picture(url).blur(radius: 18, opaque: true).scaleEffect(1.25)
                }
            }
            .overlay {
                // Keeps the bar's buttons and the clock readable on a bright picture.
                LinearGradient(colors: [.black.opacity(0.42), .black.opacity(0.05), .black.opacity(0.3)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func picture(_ url: URL) -> some View {
        RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 680, height: Self.bannerHeight * 2),
                            showsSpinner: false)
    }

    // MARK: - Facts

    private var facts: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { factItems }
            VStack(alignment: .leading, spacing: 4) { factItems }
        }
        .font(.appSystem(size: 14))
        .foregroundColor(.secondary)
    }

    @ViewBuilder
    private var factItems: some View {
        if let info {
            fact(info.isClosed ? "Invite only" : "Open", info.isClosed ? "lock.fill" : "lock.open.fill")
            if info.isPrivate { fact("Private", "eye.slash") }
        } else if state?.metadataLoaded == true {
            Text("The relay didn't send this group's details.")
        } else if groups.problem(for: ref) == nil {
            ProgressView().controlSize(.small)
        }
        if let members = state?.members {
            fact(members.count == 1 ? "1 member" : "\(members.count) members", "person.2.fill")
        } else if state?.metadataLoaded == true, info != nil {
            fact("Members hidden", "person.2.fill")
        }
    }

    private func fact(_ text: String, _ systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.appSystem(size: 12)).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
    }

    private var followsRow: some View {
        HStack(spacing: 9) {
            HStack(spacing: -9) {
                ForEach(follows.prefix(3), id: \.self) { pubkey in
                    GroupPageFace(pubkey: pubkey, size: 28)
                        .overlay(Circle().stroke(Color.platformWindowBackground, lineWidth: 2))
                }
            }
            Text(GroupPage.followsLine(follows.prefix(2).map {
                CleanMode.shown(groups.memberName($0, profiles: nostrService.profiles))
            }, total: follows.count))
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(2)
        }
        .onAppear { nostrService.fetchMissingProfiles(for: Array(follows.prefix(3))) }
    }
}
