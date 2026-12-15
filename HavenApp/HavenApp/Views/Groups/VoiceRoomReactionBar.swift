import SwiftUI

/// The voice room's emoji bar: your quick bar (custom emoji included, the
/// same one a message's hold shows) and "More emoji…" for the full picker.
/// Under the room's grid, and in the folded bar's hold (CollapsedVoiceRoomButton).
/// Livestreams keep ReactionBar.
struct VoiceRoomReactionBar: View {
    let onPick: (ReactionPick) -> Void
    /// Shown after the emoji when set (the folded bar's way into the room).
    var onOpenRoom: (() -> Void)? = nil
    @ObservedObject private var palette = EmojiPaletteStore.shared
    @State private var showingPicker = false

    private var picks: [ReactionPick] {
        Array(ReactionTapback.options(defaultContent: ConfigService.shared.config.defaultReactionEmoji).prefix(6))
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(picks, id: \.key) { pick in
                Button { choose(pick) } label: {
                    ReactionGlyph(pick, fontSize: 22)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.platformSecondaryGroupedBackground))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("React \(pick.content)")
            }
            circleButton("face.smiling", label: "More emoji") { showingPicker = true }
            if let onOpenRoom {
                circleButton("waveform", label: "Open the voice room", action: onOpenRoom)
                    .accessibilityIdentifier("voiceReactionOpenRoom")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("React")
        .accessibilityIdentifier("voiceReactionBar")
        .sheet(isPresented: $showingPicker) {
            EmojiPickerView(onSelect: { pick in
                showingPicker = false
                choose(pick)
            })
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
        }
    }

    private func circleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.appSystem(size: 17, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.platformSecondaryGroupedBackground))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func choose(_ pick: ReactionPick) {
        palette.recordUse(pick)
        onPick(pick)
    }
}
