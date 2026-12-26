import SwiftUI

/// The WOT tab's live rings (Logen, 2026-12-19, always on): people on your
/// web who are live, at any hop, have a ring, red in a stream and purple in
/// a HiveTalk room. Their face is the size of everyone else's and the ring is
/// still (Logen, 2026-12-23): the globe draws it with the face (`GlobeScene`,
/// `GlobeHopSphere`), so it needs no clock of its own. Data: `WotLiveLensService`.
enum WotLiveLens {
    /// A true purple: `havenPurple` follows the app's accent (orange).
    static let roomPurple = Color(red: 0.66, green: 0.40, blue: 1.0)

    static func color(_ kind: WotLiveSession.Kind) -> Color {
        kind == .room ? roomPurple : .red
    }

    /// Everyone live and their ring's colour. In both: the stream's, as on their card.
    static func rings(_ sessions: [WotLiveSession]) -> [String: Color] {
        var out: [String: Color] = [:]
        for session in sessions {
            for key in session.members where out[key] == nil || session.kind == .stream { out[key] = color(session.kind) }
        }
        return out
    }

    /// The ring's line on a face of radius `face`: a little heavier than a face's own edge.
    static func ringWidth(face: Double) -> Double { max(2, face * 0.2) }
}

/// The trust card's live line: where they are, and Join. A room opens its
/// HiveTalk page in Safari (no in-app join yet: "Work in progress"); a stream
/// opens the app's player, or its web page when nothing here can play it.
struct WotLiveCardRow: View {
    let session: WotLiveSession
    /// Whose card this is: a prefix-only match reads "Maybe in this room".
    let pubkey: String
    @State private var playing: LiveStream?

    private var color: Color { WotLiveLens.color(session.kind) }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.appSystem(size: 14, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(subtitle).font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
                    if session.kind == .room {
                        Text("Work in progress")
                            .font(.appSystem(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                            .foregroundColor(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            if canJoin {
                Button(action: join) {
                    Label(session.kind == .room ? "Join on HiveTalk" : "Watch",
                          systemImage: session.kind == .room ? "waveform" : "play.fill")
                        .font(.appSystem(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Capsule().fill(color))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(session.kind == .room ? "Opens the room in Safari" : "Opens the stream"))
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.14)))
        .accessibilityElement(children: .contain)
        .sheet(item: $playing) { stream in
            LiveStreamPlayerView(stream: stream)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }

    private var headline: String {
        guard session.kind == .room else { return "Live: \(session.title)" }
        return session.unconfirmed.contains(pubkey) ? "Maybe in this room: \(session.title)" : "In room \(session.title)"
    }

    private var subtitle: String {
        session.headcount > 1 ? "\(session.source) · \(session.headcount) here" : session.source
    }

    private var canJoin: Bool { session.stream != nil || session.link != nil }

    private func join() {
        if let stream = session.stream { playing = stream } else if let link = session.link { PlatformURL.openLink(link) }
    }
}
