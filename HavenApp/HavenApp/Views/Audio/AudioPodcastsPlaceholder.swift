import SwiftUI

/// The Podcasts tab until shows and episodes arrive (Audio plan B4-B6).
struct AudioPodcastsPlaceholder: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "mic")
                .font(.appSystem(size: 32, weight: .semibold))
                .foregroundColor(.secondary)
            Text("Podcasts are coming soon")
                .font(.appSystem(size: 16, weight: .semibold))
            Text("Shows from people you follow will appear here.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 60)
    }
}
