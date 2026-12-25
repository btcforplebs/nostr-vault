import SwiftUI

/// The photos and videos waiting above the DM message box: a thumbnail each,
/// in send order, with an ✕ to take one out. One that failed to send gets a
/// red outline and mark, and the first reason is written under the row.
struct DMAttachmentRow: View {
    let items: [DMPickedMedia]
    let isSending: Bool
    /// One more is still being read.
    var isReading = false
    let onRemove: (DMPickedMedia.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        tile(item)
                    }
                    if isReading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 64, height: 64)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Loading photo or video")
                    }
                }
                .padding(.horizontal, 14)
            }
            if let reason = items.first(where: { $0.failure != nil })?.failure {
                Label(failureLine(reason), systemImage: "exclamationmark.circle.fill")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.red)
                    .padding(.horizontal, 16)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(.bottom, 6)
    }

    private func failureLine(_ reason: String) -> String {
        let failed = items.filter { $0.failure != nil }.count
        guard items.count > 1 else { return reason }
        return failed == 1 ? "1 didn't send: \(reason)" : "\(failed) didn't send: \(reason)"
    }

    private func tile(_ item: DMPickedMedia) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let preview = item.preview {
                    preview.resizable().scaledToFill()
                } else if let hosted = item.hosted, hosted.isVideo {
                    VideoThumbnailView(url: hosted.item.url)
                } else if let hosted = item.hosted {
                    RetryableAsyncImage(url: hosted.item.url, contentMode: .fill, targetSize: CGSize(width: 128, height: 128))
                } else {
                    Color.secondary.opacity(0.2)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                if item.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.appSystem(size: 22))
                        .foregroundStyle(.white, .black.opacity(0.4))
                }
            }
            .overlay {
                if item.failure != nil {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red, lineWidth: 2)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.failure != nil {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.appSystem(size: 16))
                        .foregroundStyle(.white, .red)
                        .padding(3)
                }
            }

            Button {
                onRemove(item.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.appSystem(size: 18))
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(3)
            .disabled(isSending)
            .accessibilityLabel(item.isVideo ? "Remove video" : "Remove photo")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.failure.map { "Didn't send: \($0)" } ?? (item.isVideo ? "Video" : "Photo"))
    }
}
