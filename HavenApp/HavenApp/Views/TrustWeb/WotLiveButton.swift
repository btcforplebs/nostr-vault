import SwiftUI

/// The WOT tab's live button, always at the bottom left (Logen, 2026-12-23):
/// a red dot and how many are streaming, a purple dot and how many HiveTalk
/// rooms are on, the capsule the first live rings had. Its list opens the
/// stream or room. Nobody live: it stays, quiet, and a tap says so.
/// Data: `WotLiveLensService`, the same people the rings are round.
struct WotLiveButton: View {
    /// A tap with nobody live: the line to show.
    let onNobody: (String) -> Void

    @ObservedObject private var live = WotLiveLensService.shared
    @State private var listOpen = false
    /// Picked in the list; opened once the list has closed.
    @State private var picked: WotLiveSession?
    @State private var playing: LiveStream?

    private var streams: Int { live.sessions.filter { $0.kind == .stream }.count }
    private var rooms: Int { live.sessions.count - streams }

    var body: some View {
        Button {
            if live.sessions.isEmpty { onNobody(live.emptyLine) } else { listOpen = true }
        } label: {
            label
                .font(.appSystem(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .padding(.horizontal, 14)
                .frame(height: Self.height)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Live now"))
        .accessibilityValue(Text(spoken))
        .accessibilityHint(Text(live.sessions.isEmpty ? "" : "Opens the list of who's live"))
        .accessibilityAddTraits(.isButton)
        #if os(macOS)
        .help("Live now")
        #endif
        .sheet(isPresented: $listOpen, onDismiss: openPicked) {
            WotLiveList { session in
                picked = session
                listOpen = false
            }
        }
        .sheet(item: $playing) { stream in
            LiveStreamPlayerView(stream: stream)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }

    @ViewBuilder private var label: some View {
        if live.sessions.isEmpty {
            Label("Live", systemImage: "dot.radiowaves.left.and.right")
                .foregroundStyle(.white.opacity(0.55))
        } else {
            // Short of room (a small phone, large text, 100+ live), the word
            // goes first, then the larger text. A number never wraps or is cut.
            ViewThatFits(in: .horizontal) {
                WholePoints { counts(word: true) }
                WholePoints { counts(word: false) }
                WholePoints { counts(word: false) }
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
            }
            .lineLimit(1)
            .foregroundStyle(.white)
        }
    }

    private func counts(word: Bool) -> some View {
        HStack(spacing: 10) {
            if streams > 0 { count(streams, .stream) }
            if rooms > 0 { count(rooms, .room) }
            if word { Text("Live") }
        }
    }

    private func count(_ n: Int, _ kind: WotLiveSession.Kind) -> some View {
        HStack(spacing: 5) {
            Circle().fill(WotLiveLens.color(kind)).frame(width: 9, height: 9)
            Text(n.formatted())
        }
    }

    private var spoken: String {
        var parts: [String] = []
        if streams > 0 { parts.append(streams == 1 ? "1 stream" : "\(streams) streams") }
        if rooms > 0 { parts.append(rooms == 1 ? "1 room" : "\(rooms) rooms") }
        return parts.isEmpty ? live.emptyLine : parts.joined(separator: ", ")
    }

    private func openPicked() {
        guard let session = picked else { return }
        picked = nil
        if let stream = session.stream { playing = stream } else if let link = session.link { PlatformURL.openLink(link) }
    }

    #if os(iOS)
    static let height = FloatingButtonRow.buttonHeight
    #else
    static let height: CGFloat = 34
    #endif
}

/// Its content at its own size, the width rounded up to a whole point. The
/// capsule offers the label its own width back, short by a rounding error in
/// the 14th decimal: enough to wrap "10" onto two lines (Logen, 2026-12-23).
private struct WholePoints: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width.rounded(.up), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

/// Who on your web is live: the rows of the old Live now panel, with rooms.
/// It keeps up while it is open.
struct WotLiveList: View {
    let onPick: (WotLiveSession) -> Void
    @ObservedObject private var live = WotLiveLensService.shared
    @ObservedObject private var nostrService = NostrService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if live.sessions.isEmpty {
                    Text(live.emptyLine)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(live.sessions) { row($0) }
                }
            }
            .navigationTitle("Live now")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }

    private func row(_ session: WotLiveSession) -> some View {
        let color = WotLiveLens.color(session.kind)
        let host = session.members.first ?? ""
        let who = people(session)
        return Button { onPick(session) } label: {
            HStack(spacing: 10) {
                AvatarView(url: nostrService.profiles[host]?.pictureURL, pubkey: host, size: 36)
                    .overlay(Circle().strokeBorder(color, lineWidth: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(who).font(.appSystem(size: 15, weight: .semibold)).lineLimit(1)
                    Text(detail(session)).font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(session.kind == .room ? "ROOM" : "LIVE")
                    .font(.appSystem(size: 10, weight: .heavy))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session.stream == nil && session.link == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(who), \(detail(session))"))
        .accessibilityHint(Text(session.kind == .room ? "Opens the room on HiveTalk" : "Opens the stream"))
        .accessibilityAddTraits(.isButton)
    }

    /// A stream's host; the people you know in a room. A match by a short key
    /// prefix only is "Maybe", as on their card.
    private func people(_ session: WotLiveSession) -> String {
        guard session.kind == .room else { return session.members.first.map(name) ?? session.title }
        let names = session.members.prefix(2).map(name).joined(separator: ", ")
        let more = session.members.count > 2 ? " +\(session.members.count - 2)" : ""
        let sure = session.members.prefix(2).allSatisfy { !session.unconfirmed.contains($0) }
        return (sure ? "" : "Maybe ") + names + more
    }

    private func detail(_ session: WotLiveSession) -> String {
        guard session.kind == .room else { return session.title }
        return "\(session.title) · \(session.headcount) here"
    }

    private func name(_ pubkey: String) -> String {
        nostrService.profiles[pubkey]?.bestName ?? "npub…" + String(pubkey.suffix(6))
    }
}

#if os(iOS)
extension TrustWebView {
    /// The live button's place: the row My Web is on, at the other end. It
    /// steps aside with My Web, except beside the iPad's side-panel card.
    var liveHUD: some View {
        let shown = (card == nil || cardIsSidePanel) && !wotSheetOpen && !searchOpen
        return HStack(spacing: FloatingButtonRow.gap) {
            ZStack(alignment: .bottomLeading) {
                if shown {
                    ChromeFold(anchor: .bottomLeading, holdsItsPlace: false) { liveButton }
                        .transition(ShellMotion.grow(from: 0.85, anchor: .bottomLeading))
                }
            }
            Spacer(minLength: 0)
            // My Web's own size, unseen: the live button never runs under it.
            myWebButton.hidden().layoutPriority(1)
        }
        .modifier(WotLiveSlot())
        .animation(Motion.panel, value: shown)
    }
}

/// Bottom left, level with the floating button (`FloatingButtonSlot`). The
/// music mini player and a voice room's bar use that end of the row: while
/// one is up, the button sits just above it.
private struct WotLiveSlot: ViewModifier {
    @ObservedObject private var row = FloatingButtonRow.shared
    @Environment(\.floatingTabBarHeight) private var tabBarHeight

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, FloatingButtonRow.trailingInset)
            .padding(.bottom, tabBarHeight > 0 ? bottom + row.lift - row.band : 20)
    }

    /// The dock is taller than its tab bar by a whole bar, not just spacing.
    private var bottom: CGFloat {
        row.chromeHeight > row.buttonBottom + 24 ? row.chromeHeight + 6 : row.buttonBottom
    }
}
#endif

extension TrustWebView {
    var liveButton: some View {
        WotLiveButton { line in
            filterNote.show(FilterNote(icon: "dot.radiowaves.left.and.right", text: line, dimmed: true))
        }
    }
}
