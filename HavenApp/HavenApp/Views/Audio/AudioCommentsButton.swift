import SwiftUI

/// A "Comments" button that opens `AudioCommentsView` in a sheet, for the
/// player's song page (Audio plan B7). Shows nothing for an item with no
/// address to comment on (a Wavlake catalog song, a live stream).
struct AudioCommentsButton: View {
    let target: AudioCommentTarget?
    var showsWord = true
    var inset: CGFloat = 14
    @State private var showing = false

    /// The player's item, when it has something comments can point at.
    static func target(for track: PlayerTrack) -> AudioCommentTarget? {
        switch track.source {
        case .nostrTrack(let address): return AudioCommentTarget(trackAddress: address)
        case .episode(let guid): return guid.isEmpty ? nil : .podcast(.episode(guid), hint: nil)
        case .wavlake, .web, .none: return nil
        }
    }

    var body: some View {
        if let target {
            Button { showing = true } label: {
                Group {
                    if showsWord { Label("Comments", systemImage: "bubble.left") } else { Image(systemName: "bubble.left") }
                }
                .font(.appSystem(size: 14, weight: .semibold))
                .padding(.horizontal, inset)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Comments")
            .sheet(isPresented: $showing) {
                ScrollView {
                    AudioCommentsView(target: target).padding(16)
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 520)
                #endif
                .presentationDetents([.medium, .large])
            }
        }
    }
}
