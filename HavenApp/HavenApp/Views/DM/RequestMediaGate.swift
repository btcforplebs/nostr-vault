import SwiftUI

/// A photo or video in a message request: a fixed-size "Tap to load" box
/// until you tap it. What it covers is not made before that, so nothing is
/// asked for: no picture, no type check, no frame of the video. Once the
/// request is accepted `waits` is false and media loads as usual.
/// Android twin: the same box in its message bubble.
struct RequestMediaGate<Content: View>: View {
    let url: URL
    let messageID: String
    let waits: Bool
    let size: CGFloat
    /// "photo", "video" or "file", for VoiceOver.
    let what: String
    @ViewBuilder let content: () -> Content
    @State private var tapped = false

    var body: some View {
        if !waits || tapped || RequestMediaTaps.has(url, in: messageID) {
            content()
        } else {
            Button {
                RequestMediaTaps.add(url, in: messageID)
                tapped = true
            } label: {
                ZStack {
                    Rectangle().fill(Color.gray.opacity(0.12))
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle").font(.appSystem(size: 26, weight: .medium))
                        Text("Tap to load").font(.appSystem(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.accentText)
                }
                .frame(width: size, height: size)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Load \(what)")
        }
    }
}

/// What was tapped open this session, so scrolling away and back keeps it.
@MainActor
enum RequestMediaTaps {
    private static var opened = Set<String>()
    static func has(_ url: URL, in messageID: String) -> Bool { opened.contains(messageID + "|" + url.absoluteString) }
    static func add(_ url: URL, in messageID: String) { opened.insert(messageID + "|" + url.absoluteString) }
}
