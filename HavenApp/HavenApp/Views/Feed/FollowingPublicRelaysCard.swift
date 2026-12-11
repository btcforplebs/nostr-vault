import SwiftUI

/// Following's one-time question (Logen 2026-12-10): look for the follows
/// with no relay list on public relays? The answer is saved in
/// `HavenConfig.followingPublicRelays`; Settings > Feed changes it later.
/// Same text on Android and web.
struct FollowingPublicRelaysCard: View {
    @EnvironmentObject var configService: ConfigService
    /// Nil until the relay-list asks have settled, so a list still on its way
    /// doesn't count as missing.
    @State private var count: Int?

    var body: some View {
        // A zero-height anchor so `.task` runs while the card is hidden: on
        // an empty view it never starts, and the count is what shows it.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if configService.config.followingPublicRelays == nil, let count, count > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text(FollowingPublicRelays.cardText(count: count))
                        .font(.appSystem(size: 14))
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 16) {
                        Button("Yes") { configService.config.followingPublicRelays = true }
                            .font(.appSystem(size: 14, weight: .semibold))
                            .foregroundColor(.accentText)
                        Button("Not now") { configService.config.followingPublicRelays = false }
                            .font(.appSystem(size: 14))
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.havenPurple.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.havenPurple.opacity(0.35), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .task {
            // The asks settle within seconds; check until they have.
            while configService.config.followingPublicRelays == nil, !Task.isCancelled {
                count = FeedService.shared.followsWithoutRelayList()
                if count != nil { break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}
