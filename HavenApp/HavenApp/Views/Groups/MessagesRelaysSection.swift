import SwiftUI

/// Groups on top of Messages: one picture per relay, newest activity first,
/// with how much is new and who is in voice. A tap opens the relay's chats
/// (`RelayChatsList`). Rows come ready from `MessagesRelays`; drawing them
/// asks nothing of a relay. Android twin: ui/screens/groups (to come).
struct MessagesRelaysSection: View {
    let onOpen: (String) -> Void
    let onJoin: () -> Void
    @ObservedObject private var relays = MessagesRelays.shared

    /// From here on Join sits in the header, so it is there without scrolling.
    private static let headerJoinFrom = 4

    var body: some View {
        let rows = relays.rows
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Groups")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if rows.count >= Self.headerJoinFrom {
                    Button(action: onJoin) {
                        Label("Join", systemImage: "plus")
                            .labelStyle(TightLabel())
                            .font(.appSystem(size: 15, weight: .semibold))
                            .foregroundColor(.accentText)
                            .padding(.leading, 20)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Join or add a relay")
                }
            }
            .frame(minHeight: 36)
            .padding(.horizontal, 20)
            if rows.isEmpty {
                Button(action: onJoin) { empty }
                    .buttonStyle(.plain)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 2) {
                        ForEach(rows) { relay in
                            Button { onOpen(relay.url) } label: { MessagesRelayFace(relay: relay) }
                                .buttonStyle(.plain)
                        }
                        if rows.count < Self.headerJoinFrom {
                            Button(action: onJoin) { join }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Join or add a relay")
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: MessagesRelayFace.height)
            }
        }
        .padding(.bottom, 8)
    }

    private var plus: some View {
        ZStack {
            Circle().fill(Color.havenPurple.opacity(0.14))
            Image(systemName: "plus")
                .font(.appSystem(size: 20, weight: .semibold))
                .foregroundColor(.accentText)
        }
        .frame(width: MessagesRelayFace.picture, height: MessagesRelayFace.picture)
    }

    private var join: some View {
        VStack(spacing: 4) {
            plus.padding(.vertical, 5)
            Text("Join")
                .font(.appSystem(size: 12, weight: .medium))
                .foregroundColor(.accentText)
        }
        .frame(width: MessagesRelayFace.width)
        .contentShape(Rectangle())
    }

    private var empty: some View {
        HStack(spacing: 14) {
            plus
            VStack(alignment: .leading, spacing: 3) {
                Text("Join a group")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.accentText)
                Text("With its link or its relay's address, or start your own.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A label with its icon close to its words.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

/// One relay: picture, name, new messages, and a green ring while people talk.
private struct MessagesRelayFace: View {
    let relay: MessagesRelay
    static let picture: CGFloat = 60
    static let width: CGFloat = 82
    static let height: CGFloat = 94

    var body: some View {
        let voice = relay.inVoice
        VStack(spacing: 4) {
            GroupPicture(url: relay.iconURL, size: Self.picture, mark: "server.rack")
                .overlay {
                    if voice > 0 {
                        Circle().stroke(Color.liveGreen, lineWidth: 2.5).padding(-4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if voice > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "waveform").font(.appSystem(size: 9, weight: .bold))
                            Text("\(voice)").font(.appSystem(size: 11, weight: .bold)).monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Capsule().fill(Color.liveGreen))
                        .padding(2)
                        .background(Capsule().fill(Color.platformWindowBackground))
                        .fixedSize()
                        .offset(y: 8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if relay.unread > 0 {
                        UnreadCount(count: relay.unread)
                            .padding(2)
                            .background(Capsule().fill(Color.platformWindowBackground))
                            // Its middle stays put, so a wide count grows both ways.
                            .frame(width: 26, height: 26)
                            .offset(x: 7, y: -5)
                    }
                }
                .padding(.vertical, 5)
            Text(CleanMode.shown(relay.name))
                .font(.appSystem(size: 12, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .padding(.horizontal, 3)
        }
        .frame(width: Self.width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(CleanMode.shown(relay.name)))
        .accessibilityValue(Text(relay.spoken))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("messages.relay")
    }
}
