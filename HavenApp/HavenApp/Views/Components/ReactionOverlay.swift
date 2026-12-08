import SwiftUI

/// One burst of reactions for a voice room or a livestream on screen (plan
/// §5c): arrivals go in through `add`, `bubbles` is what floats, and a timer
/// runs only while a bubble is up. The rules are ReactionBurst. Web:
/// components/ReactionOverlay.jsx useReactionBurst.
@MainActor
final class ReactionBurstModel: ObservableObject {
    @Published private(set) var bubbles: [ReactionBurst.Bubble] = []
    private var burst = ReactionBurst()
    private var gate = ReactionSendGate()
    private var fade: Task<Void, Never>?

    private var now: TimeInterval { Date().timeIntervalSince1970 }

    func add(_ reaction: ReactionBurst.Reaction) {
        let t = now
        if burst.add(reaction, now: t) { refresh(t) }
    }

    /// The local send throttle: whether a tap now may go out (one per 300 ms).
    func allow() -> Bool { gate.allow(at: now) }

    private func refresh(_ t: TimeInterval) {
        bubbles = burst.liveBubbles(at: t)
        fade?.cancel()
        guard let next = burst.nextFade(at: t) else { return }
        fade = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, next - t) * 1_000_000_000) + 20_000_000)
            guard !Task.isCancelled, let self else { return }
            self.refresh(self.now)
        }
    }

    deinit { fade?.cancel() }
}

/// The bubbles: emoji, ×N past one, and up to 3 tiny faces. They rise up the
/// right edge of the room grid or the video and fade after 3 s; never in a
/// chat column. With Reduce Motion they fade in place. `faceOk` says whose
/// picture may load; everyone else gets a drawn face, so a stranger's picture
/// host learns nothing.
struct ReactionOverlay: View {
    @ObservedObject var model: ReactionBurstModel
    let faceOk: (String) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(model.bubbles) { bubble in
                bubbleView(bubble)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.bubbles)
        .padding(10)
        .allowsHitTesting(false)
    }

    private func bubbleView(_ x: ReactionBurst.Bubble) -> some View {
        HStack(spacing: 4) {
            Text(x.emoji).font(.appSystem(size: 22))
            if x.count > 1 {
                Text("×\(x.count)")
                    .font(.appSystem(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .contentTransition(.numericText())
            }
            HStack(spacing: -5) {
                ForEach(x.faces, id: \.self) { pk in
                    AvatarView(url: faceOk(pk) ? NostrService.shared.profiles[pk]?.pictureURL : nil,
                               pubkey: pk, size: 16, load: faceOk(pk))
                        .clipShape(Circle())
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().stroke(x.mine ? Color.havenPurple : .clear, lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(x.count > 1 ? "\(x.emoji) \(x.count) times" : x.emoji)
    }
}
