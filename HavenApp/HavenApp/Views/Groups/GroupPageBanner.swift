import SwiftUI

/// The top of a group's page: its banner, or its picture
/// blurred, or a plain tint.
struct GroupPageBanner: View {
    static let height: CGFloat = 176

    let banner: URL?
    let picture: URL?

    var body: some View {
        Color.havenPurple.opacity(0.25)
            .frame(height: Self.height)
            .overlay {
                if let url = banner {
                    image(url)
                } else if let url = picture {
                    image(url).blur(radius: 18, opaque: true).scaleEffect(1.25)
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

    private func image(_ url: URL) -> some View {
        RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 680, height: Self.height * 2),
                            showsSpinner: false)
    }
}

/// A small mark and a few words under a name: "Open", "86 members".
struct GroupPageFact: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.appSystem(size: 12)).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
    }
}
