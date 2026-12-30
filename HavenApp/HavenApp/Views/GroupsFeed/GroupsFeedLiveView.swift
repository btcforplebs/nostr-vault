import SwiftUI

/// Who is streaming from the chosen relay now.
struct GroupsFeedLiveView: View {
    @ObservedObject private var live = GroupsFeedLive.shared

    var body: some View {
        VStack(spacing: 14) {
            ForEach(live.live) { GroupRelayLiveCard(stream: $0) }
            Text(live.live.isEmpty ? "Nobody is live right now. When a member goes live on this relay, it shows here."
                                   : "When a member goes live on this relay, it shows here.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.vertical, live.live.isEmpty ? 60 : 14)
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .onAppear { live.recheck() }
    }
}
