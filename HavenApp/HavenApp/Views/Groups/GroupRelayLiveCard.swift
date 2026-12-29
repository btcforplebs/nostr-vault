import SwiftUI

/// Someone streaming from a relay right now, on its page. From someone
/// outside your web only the fact shows: no picture is fetched and their
/// title isn't, as the group chats fold them.
struct GroupRelayLiveCard: View {
    let stream: LiveStream
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared
    @State private var watching = false

    private var isInWeb: Bool {
        GroupVoiceSpeakerPick.showsFace(stream.authorPubkey, in: feed.feedGate, me: groups.account)
    }

    var body: some View {
        let title = isInWeb ? stream.title.map(CleanMode.shown) ?? "Live stream" : "Live stream"
        let name = CleanMode.shown(groups.memberName(stream.authorPubkey, profiles: nostrService.profiles))
        Button { watching = true } label: {
            Color.havenPurple.opacity(0.25)
                .frame(height: 172)
                .overlay {
                    if isInWeb, let url = stream.imageURL, url.scheme?.lowercased() == "https" {
                        RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 680, height: 344), showsSpinner: false)
                    }
                }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .topLeading) {
                    Label("Live", systemImage: "video.fill")
                        .font(.appSystem(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.liveGreen))
                        .padding(12)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 10) {
                        GroupPageFace(pubkey: stream.authorPubkey, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.appSystem(size: 15, weight: .semibold))
                            Text(name).font(.appSystem(size: 12))
                        }
                        .lineLimit(1)
                        .foregroundStyle(.white)
                    }
                    .padding(12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live: \(title), \(name)")
        .accessibilityAddTraits(.isButton)
        .onAppear { nostrService.fetchMissingProfiles(for: [stream.authorPubkey]) }
        .sheet(isPresented: $watching) {
            LiveStreamPlayerView(stream: stream)
                .environmentObject(nostrService)
                .environmentObject(ConfigService.shared)
        }
    }
}
