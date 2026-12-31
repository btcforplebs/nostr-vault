import SwiftUI

/// Which side of the zaps pill.
enum DashboardZapsSideChoice: String, Identifiable, Hashable {
    case received, sent
    var id: String { rawValue }

    var label: String { self == .received ? "sats zapped to you" : "sats you zapped" }
    var symbol: String { self == .received ? "arrow.down.left" : "arrow.up.right" }

    func tint(_ scheme: ColorScheme) -> Color {
        switch self {
        case .received: return .havenZapGold
        // Lighter on dark, so the arrow reads against the card.
        case .sent: return scheme == .dark ? Color(red: 1, green: 0.478, blue: 0.271) : .havenZapOut
        }
    }
}

/// The Dashboard's zaps card: the lightning pill, then the two numbers. Rolling
/// last 24 hours. Tapping a colour or its number opens that side's list.
struct DashboardZapsCard: View {
    let onOpen: (DashboardZapsSideChoice) -> Void
    let onRetry: () -> Void

    @ObservedObject private var store = DashboardZapsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    /// The sides fill and the bolt slides from the middle once, when the numbers first show.
    @State private var settled = false

    private var isLoading: Bool { store.received == .loading || store.sent == .loading }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { title; Spacer(minLength: 8); window }
                VStack(alignment: .leading, spacing: 2) { title; window }
            }
            pill
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    number(.received, alignment: .leading)
                    Spacer(minLength: 0)
                    number(.sent, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 14) {
                    number(.received, alignment: .leading)
                    number(.sent, alignment: .leading)
                }
            }
            if store.received.sats == 0, store.sent.sats == 0 {
                Text("No zaps in the last 24 hours")
                    .font(.appFootnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .onAppear { settle() }
        .onChange(of: isLoading) { _, _ in settle() }
    }

    private var title: some View {
        HStack(spacing: 6) {
            Image(systemName: "bolt.fill").foregroundColor(.havenZapGold)
            Text("Zaps").font(.appHeadline)
        }
    }

    private var window: some View {
        Text("last 24 hours").font(.appCaption).foregroundColor(.secondary)
    }

    private var pill: some View {
        ZapPillView(received: store.received.sats, sent: store.sent.sats, isLoading: isLoading,
                    progress: settled ? 1 : 0)
            .overlay {
                GeometryReader { proxy in
                    let x = isLoading ? proxy.size.width / 2
                        : ZapPillView.boltX(received: store.received.sats, sent: store.sent.sats, width: proxy.size.width)
                    HStack(spacing: 0) {
                        Color.clear.contentShape(Rectangle()).frame(width: x)
                            .onTapGesture { tapped(.received) }
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { tapped(.sent) }
                    }
                }
                .accessibilityHidden(true)
            }
    }

    private func number(_ side: DashboardZapsSideChoice, alignment: HorizontalAlignment) -> some View {
        let state = side == .received ? store.received : store.sent
        return Button { tapped(side) } label: {
            VStack(alignment: alignment, spacing: 2) {
                switch state {
                case .known(let zaps):
                    let sats = zaps.reduce(0) { $0 + $1.sats }
                    HStack(spacing: 6) {
                        Image(systemName: side.symbol).font(.appSubheadline.weight(.semibold)).foregroundColor(side.tint(scheme))
                        Text(sats.formatted(.number)).font(.appTitle2.monospacedDigit()).foregroundColor(.primary)
                    }
                    Text(side.label).font(.appFootnote).foregroundColor(.secondary)
                case .couldntCheck:
                    Text("Couldn’t check").font(.appHeadline).foregroundColor(.primary)
                    Text((side == .received ? "zaps to you" : "zaps you sent") + " · Try again")
                        .font(.appFootnote).foregroundColor(.secondary)
                case .loading:
                    Text("–").font(.appTitle2).foregroundColor(.secondary)
                    Text(side.label).font(.appFootnote).foregroundColor(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(side, state))
    }

    /// VoiceOver reads the two numbers, not the pill.
    static func spoken(_ side: DashboardZapsSideChoice, _ state: DashboardZapSide) -> String {
        switch state {
        case .known(let zaps): return "\(zaps.reduce(0) { $0 + $1.sats }.formatted(.number)) \(side.label), last 24 hours"
        case .couldntCheck: return "Couldn’t check \(side == .received ? "zaps to you" : "zaps you sent"). Try again"
        case .loading: return "Checking \(side.label)"
        }
    }

    private func tapped(_ side: DashboardZapsSideChoice) {
        switch side == .received ? store.received : store.sent {
        case .known: onOpen(side)
        case .couldntCheck: onRetry()
        case .loading: break
        }
    }

    private func settle() {
        guard !isLoading, !settled else { return }
        if reduceMotion { settled = true } else {
            withAnimation(.timingCurve(0.3, 0.9, 0.3, 1, duration: 0.55).delay(0.1)) { settled = true }
        }
    }
}
