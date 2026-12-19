import SwiftUI

/// The WOT tab's Live lens (Logen, 2026-12-19): the globe dims and people on
/// your web who are live pulse with a ring, red in a stream and purple in a
/// HiveTalk room. Nodes stay where WOT puts them. Data: `WotLiveLensService`.
enum WotLiveLens {
    /// The ⋯ menu's switch.
    static let key = "wotLiveLens"
    /// A true purple: `havenPurple` follows the app's accent (orange).
    static let roomPurple = Color(red: 0.66, green: 0.40, blue: 1.0)

    static func color(_ kind: WotLiveSession.Kind) -> Color {
        kind == .room ? roomPurple : .red
    }
}

/// The lens over the globe. Tapping a live person (`focus`) keeps their room
/// or stream bright and dims the other live people.
struct WotLiveLensLayer: View {
    let point: (String?, CGSize) -> CGPoint?
    let avatar: (String, CGFloat) -> AnyView
    let me: String
    var focus: String? = nil

    @ObservedObject private var live = WotLiveLensService.shared

    private static let face: CGFloat = 40

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let lit = focus.flatMap { live.session(for: $0) }?.id
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.62)))
                if let core = point(nil, size) { drawFace(&context, key: me, at: core, color: nil, t: t, dim: lit != nil) }
                var drawn = Set<String>()
                for s in live.sessions {
                    let dim = lit != nil && lit != s.id
                    for (i, key) in s.members.enumerated() where drawn.insert(key).inserted {
                        guard let p = point(key, size) else { continue }
                        drawFace(&context, key: key, at: p, color: WotLiveLens.color(s.kind),
                                 t: t + Double(i) * 0.4, dim: dim)
                    }
                }
            } symbols: {
                avatar(me, Self.face).tag(me)
                ForEach(liveKeys, id: \.self) { key in avatar(key, Self.face).tag(key) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var liveKeys: [String] {
        var seen = Set([me])
        return live.sessions.flatMap(\.members).filter { seen.insert($0).inserted }
    }

    private func drawFace(_ context: inout GraphicsContext, key: String, at p: CGPoint, color: Color?, t: Double,
                          dim: Bool) {
        let r = Self.face / 2
        context.opacity = dim ? 0.3 : 1
        if let color, !dim {
            // One pulse every 1.6 s, swelling out and fading.
            let phase = t.truncatingRemainder(dividingBy: 1.6) / 1.6
            let pr = r + 4 + 16 * phase
            context.stroke(Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: pr * 2, height: pr * 2)),
                           with: .color(color.opacity(0.9 * (1 - phase))), lineWidth: 3)
        }
        if let symbol = context.resolveSymbol(id: key) {
            context.draw(symbol, at: p)
        }
        if let color {
            let rr = r + 2
            context.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)),
                           with: .color(color), lineWidth: 3)
        }
        context.opacity = 1
    }
}

/// The trust card's live line: where they are, and Join. A room opens its
/// HiveTalk page in Safari (no in-app join yet: "Work in progress"); a stream
/// opens the app's player, or its web page when nothing here can play it.
struct WotLiveCardRow: View {
    let session: WotLiveSession
    @State private var playing: LiveStream?

    private var color: Color { WotLiveLens.color(session.kind) }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.kind == .room ? "In room \(session.title)" : "Live: \(session.title)")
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

    private var subtitle: String {
        session.headcount > 1 ? "\(session.source) · \(session.headcount) here" : session.source
    }

    private var canJoin: Bool { session.stream != nil || session.link != nil }

    private func join() {
        if let stream = session.stream { playing = stream } else if let link = session.link { PlatformURL.openLink(link) }
    }
}
