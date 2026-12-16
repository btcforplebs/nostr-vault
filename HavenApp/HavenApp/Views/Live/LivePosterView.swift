import SwiftUI

/// A live stream's picture while its video has no frame yet: the stream
/// window opening, or reopening from the mini player. Loaded through the
/// media engine (E3), with a spinner over it, so the window is never a
/// plain black box (E2). `FullScreenVideoPlayer` fades it on the first frame.
struct LivePosterView: View {
    let url: URL?
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(Color.black.opacity(0.25))
            }
            ProgressView().tint(.white)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url = MediaCacheService.offMeshURL(url) else { return }
            let request = MediaEngine.Request(url: url, purpose: .feed, points: 400)
            if let cached = MediaEngine.shared.memoryImage(request, lowData: LowDataNow.isOn) {
                image = cached
                return
            }
            image = try? await MediaEngine.shared.image(request, lowData: LowDataNow.isOn)
        }
    }
}
