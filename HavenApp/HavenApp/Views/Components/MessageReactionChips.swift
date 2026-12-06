import SwiftUI

/// The reactions on a chat bubble (DM or group), as small chips that sit on
/// the bubble's bottom corner like iMessage tapbacks: one per emoji, with a
/// count when more than one person sent it, outlined in the accent when one
/// of them is you. At most four; the rest read "+n". Tapping them lists who reacted.
/// Android twin: none yet (spec RESEARCH/NV_MESSAGES_MENTIONS_REACTIONS_2026_12_03.md §3).
struct MessageReactionChips: View, Equatable {
    let chips: [ReactionGrouping.Group]
    /// The account's pubkey, to mark your own reaction.
    let me: String

    static let shown = 4
    /// How far the chips hang below the bubble; the bubble leaves this much room.
    static let overhang: CGFloat = 14

    var body: some View {
        HStack(spacing: 3) {
            ForEach(chips.prefix(Self.shown), id: \.key) { chip in
                let mine = chip.reactorPubkeys.contains(me.lowercased())
                HStack(spacing: 2) {
                    ReactionGlyph(chip.emoji, custom: chip.custom, fontSize: 13)
                    if chip.count > 1 {
                        Text("\(chip.count)")
                            .font(.appSystem(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.platformSecondaryGroupedBackground))
                .overlay(Capsule().stroke(mine ? Color.havenPurple : Color.platformSeparator, lineWidth: mine ? 1.2 : 0.8))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chip.count > 1 ? "\(chip.emoji) \(chip.count)" : chip.emoji)
            }
            if chips.count > Self.shown {
                Text("+\(chips.count - Self.shown)")
                    .font(.appSystem(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.platformSecondaryGroupedBackground))
            }
        }
    }
}

extension View {
    /// The chips on the bubble's bottom corner: trailing for a received
    /// bubble, leading for a sent one (the corner away from its tail).
    /// Tapping them lists who reacted (MessageReactorsSheet).
    @ViewBuilder
    func messageReactionChips(_ chips: [ReactionGrouping.Group], me: String, fromMe: Bool) -> some View {
        if chips.isEmpty {
            self
        } else {
            modifier(MessageReactionChipsOverlay(chips: chips, me: me, fromMe: fromMe))
        }
    }
}

private struct MessageReactionChipsOverlay: ViewModifier {
    let chips: [ReactionGrouping.Group]
    let me: String
    let fromMe: Bool
    @EnvironmentObject private var nostrService: NostrService
    @State private var showingReactors = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: fromMe ? .bottomLeading : .bottomTrailing) {
                Button { showingReactors = true } label: {
                    MessageReactionChips(chips: chips, me: me)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows who reacted")
                .offset(x: fromMe ? -6 : 6, y: MessageReactionChips.overhang)
            }
            .padding(.bottom, MessageReactionChips.overhang)
            .sheet(isPresented: $showingReactors) {
                MessageReactorsSheet(chips: chips, me: me, nostrService: nostrService)
                    #if os(iOS)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    #else
                    .frame(minWidth: 320, minHeight: 360)
                    #endif
            }
    }
}
