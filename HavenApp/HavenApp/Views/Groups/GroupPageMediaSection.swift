import SwiftUI

/// "Photos and videos" on a group's page: the newest six, and See all.
/// Nothing when the messages have none.
struct GroupPageMediaSection: View {
    let ref: GroupRef
    let media: [GroupPage.Media]
    let onOpen: (URL, [URL]) -> Void
    let zoom: Namespace.ID

    var body: some View {
        if !media.isEmpty {
            GroupPageSection(title: "Photos and videos") {
                if media.count > GroupPage.mediaCells {
                    NavigationLink("See all") { GroupPageMediaView(ref: ref, media: media) }
                }
            } content: {
                GroupPageMediaGrid(media: Array(media.prefix(GroupPage.mediaCells)), all: media.map(\.url),
                                   columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3),
                                   onOpen: onOpen, zoom: zoom)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

/// Every photo and video in the messages the page has.
struct GroupPageMediaView: View {
    let ref: GroupRef
    let media: [GroupPage.Media]
    @ObservedObject private var groups = GroupService.shared
    @State private var showingMedia: IdentifiableURL?
    @Namespace private var zoom

    var body: some View {
        ScrollView {
            GroupPageMediaGrid(media: media, all: media.map(\.url),
                               columns: [GridItem(.adaptive(minimum: 110), spacing: 3)],
                               onOpen: { showingMedia = IdentifiableURL(url: $0, allURLs: $1) }, zoom: zoom)
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .navigationTitle("Photos and videos")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // The page's own read ends when it is covered; this keeps it going.
        .onAppear { groups.startPreview(ref) }
        .onDisappear { groups.endPreview(ref) }
        .mediaViewer(item: $showingMedia, namespace: zoom)
    }
}

private struct GroupPageMediaGrid: View {
    let media: [GroupPage.Media]
    let all: [URL]
    let columns: [GridItem]
    let onOpen: (URL, [URL]) -> Void
    let zoom: Namespace.ID
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        LazyVGrid(columns: columns, spacing: 3) {
            ForEach(media) { item in
                Button { onOpen(item.url, all) } label: {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay { GroupPageTile(media: item) }
                        .clipped()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mediaZoomSource(item.url, namespace: zoom)
                .accessibilityLabel((item.isVideo ? "Video from " : "Photo from ")
                    + CleanMode.shown(groups.memberName(item.sender, profiles: nostrService.profiles)))
            }
        }
    }
}

/// A photo, or a video's frame with a play mark, filling its square. Loaded
/// as the chat's are: small copies and tap-to-load in Low data, and a video's
/// frame by byte range.
struct GroupPageTile: View {
    let media: GroupPage.Media
    @State private var frame: PlatformImage?

    var body: some View {
        if media.isVideo {
            Color.platformTertiaryGroupedBackground
                .overlay {
                    if let frame { Image(platformImage: frame).resizable().scaledToFill() }
                }
                .clipped()
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "play.fill")
                        .font(.appSystem(size: 15))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.6), radius: 3)
                        .padding(8)
                }
                .task(id: media.url) {
                    if let known = MediaCacheService.shared.memoryThumbnail(for: media.url) { frame = known; return }
                    frame = await MediaVideoStill.still(for: media.url)
                }
        } else {
            RetryableAsyncImage(url: media.url, contentMode: .fill, targetSize: CGSize(width: 220, height: 220),
                                showsSpinner: false)
        }
    }
}
