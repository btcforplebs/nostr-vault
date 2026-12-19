import SwiftUI

/// MOCKUP ONLY (Logen's "Live" lens idea for the WOT tab, 2026-12-19).
/// Fake, hardcoded live sessions: no network, no NIP-53, no relay posts.
/// The people are picked from whoever the globe already shows as faces, so
/// nodes stay where WOT puts them.
enum WotLiveLensMock {
    static let key = "wotLiveLensMock"
    static let roomPurple = Color(red: 0.66, green: 0.40, blue: 1.0)

    enum Kind { case room, stream }

    struct Session: Identifiable {
        let id: Int
        let kind: Kind
        let title: String
        /// "HiveTalk" or "Voice room" for a room; the host app for a stream.
        let source: String
        var members: [String] = []

        /// A true purple: `havenPurple` follows the app's accent (orange).
        var color: Color { kind == .room ? WotLiveLensMock.roomPurple : .red }
        var line: String { kind == .room ? "In room \(title)" : "Live: \(title)" }
    }

    /// The fake schedule: how many people each session takes off the globe.
    private static let plan: [(Kind, String, String, Int)] = [
        (.room, "Bitcoin Builders", "HiveTalk", 3),
        (.stream, "Building NV, live", "zap.stream", 2),
        (.room, "Late Night Vault", "Voice room", 2),
        (.stream, "Saturday Ride", "zap.stream", 1),
    ]

    /// Sessions seated on `faces` (the globe's faces, less you).
    @MainActor private(set) static var sessions: [Session] = []

    @MainActor static func seat(on faces: [String]) {
        var pool = faces[...]
        sessions = plan.enumerated().map { i, item in
            var s = Session(id: i, kind: item.0, title: item.1, source: item.2)
            // Every other face, so live people spread round the globe.
            while s.members.count < item.3, let next = pool.popFirst() {
                s.members.append(next)
                _ = pool.popFirst()
            }
            return s
        }.filter { !$0.members.isEmpty }
    }

    @MainActor static func session(for key: String) -> Session? {
        sessions.first { $0.members.contains(key) }
    }
}

/// The lens over the globe: everything else dims; live people pulse with a
/// ring (purple room, red stream) and the same session is joined by lines.
struct WotLiveLensLayer: View {
    let point: (String?, CGSize) -> CGPoint?
    let avatar: (String, CGFloat) -> AnyView
    let me: String

    private static let face: CGFloat = 40

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.62)))
                if let core = point(nil, size) { drawFace(&context, key: me, at: core, color: nil, t: t) }
                for s in WotLiveLensMock.sessions {
                    let pts = s.members.compactMap { point($0, size) }
                    if pts.count > 1 {
                        var path = Path()
                        path.addLines(pts)
                        context.stroke(path, with: .color(s.color.opacity(0.35)), lineWidth: 7)
                        context.stroke(path, with: .color(s.color), lineWidth: 2)
                    }
                }
                for s in WotLiveLensMock.sessions {
                    for (i, key) in s.members.enumerated() {
                        guard let p = point(key, size) else { continue }
                        drawFace(&context, key: key, at: p, color: s.color, t: t + Double(i) * 0.4)
                    }
                }
            } symbols: {
                avatar(me, Self.face).tag(me)
                ForEach(WotLiveLensMock.sessions.flatMap(\.members), id: \.self) { key in
                    avatar(key, Self.face).tag(key)
                }
            }
        }
        .overlay(alignment: .bottomLeading) { legend.padding(.leading, 16).padding(.bottom, 118) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var legend: some View {
        let s = WotLiveLensMock.sessions
        let rooms = s.filter { $0.kind == .room }.reduce(0) { $0 + $1.members.count }
        let live = s.filter { $0.kind == .stream }.reduce(0) { $0 + $1.members.count }
        return HStack(spacing: 12) {
            Label { Text("\(rooms) in rooms") } icon: { Circle().fill(WotLiveLensMock.roomPurple).frame(width: 9, height: 9) }
            Label { Text("\(live) streaming") } icon: { Circle().fill(Color.red).frame(width: 9, height: 9) }
        }
        .font(.appSystem(size: 13, weight: .semibold))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Capsule().fill(.ultraThinMaterial))
    }

    private func drawFace(_ context: inout GraphicsContext, key: String, at p: CGPoint, color: Color?, t: Double) {
        let r = Self.face / 2
        if let color {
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
    }
}

/// The trust card's live line and Join (mock: Join does nothing).
struct WotLiveCardRow: View {
    let session: WotLiveLensMock.Session

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(session.color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.line).font(.appSystem(size: 14, weight: .semibold)).lineLimit(1)
                Text(session.kind == .room ? "\(session.source) · \(session.members.count) here" : session.source)
                    .font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            Button {} label: {
                Label("Join", systemImage: session.kind == .room ? "waveform" : "play.fill")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(session.color))
                    .foregroundColor(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(session.color.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }
}

/// The bar's Live lens switch (mock).
struct WotLiveLensButton: View {
    @AppStorage(WotLiveLensMock.key) private var on = false

    var body: some View {
        IconFilterButton(icon: "dot.radiowaves.left.and.right", tooltip: "Live lens",
                         isSelected: on, color: .red) { on.toggle() }
    }
}
