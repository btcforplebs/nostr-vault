import SwiftUI

/// "Active recently" under the voice room strip of a group chat: faces of
/// whoever posted in the last 10 minutes (GroupActivity), from messages
/// already loaded. Hidden when nobody has. Names only from the profile cache.
/// Android twin: none yet (spec RESEARCH/NV_MESSAGES_PRESENCE_2026_12_03.md §4).
struct GroupActiveRecentlyRow: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    /// Re-read once a minute, so someone drops off when their 10 minutes pass.
    @State private var now = Date()
    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private static let maxFaces = 6

    private var active: [String] {
        let posts = (groups.states[ref]?.timeline.messages ?? []).map { (pubkey: $0.senderPubkey, createdAt: $0.createdAt) }
        return GroupActivity.activeRecently(posts, me: groups.account, now: now)
    }

    var body: some View {
        let people = active
        if !people.isEmpty {
            HStack(spacing: 8) {
                Circle().fill(Color.green).frame(width: 7, height: 7).accessibilityHidden(true)
                Text("Active recently")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                HStack(spacing: -6) {
                    ForEach(people.prefix(Self.maxFaces), id: \.self) { pubkey in
                        AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 22)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.platformWindowBackground, lineWidth: 1.5))
                    }
                }
                Text(names(people))
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Active recently: \(names(people))")
            .onReceive(tick) { now = $0 }
        }
    }

    private func names(_ people: [String]) -> String {
        let shown = people.prefix(2).map { CleanMode.shown(groups.memberName($0, profiles: nostrService.profiles)) }
        let rest = people.count - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
    }
}
