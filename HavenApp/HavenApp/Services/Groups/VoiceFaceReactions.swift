import Foundation

/// The reactions showing on faces in the voice room now (RoomFaceReactions
/// holds the rules). Its own object, so a reaction redraws the faces and not
/// everything watching GroupVoiceService. A timer runs only while one is up.
@MainActor
final class VoiceFaceReactions: ObservableObject {
    @Published private(set) var faces: [String: RoomFaceReactions.Face] = [:]
    private var state = RoomFaceReactions()
    private var gate = ReactionSendGate()
    private var fade: Task<Void, Never>?

    private var now: TimeInterval { Date().timeIntervalSince1970 }

    /// Whether your tap now may go out: one per 300 ms, 5 in any 2 s.
    func allowSend(from me: String) -> Bool {
        let t = now
        guard state.allows(me, now: t) else { return false }
        return gate.allow(at: t)
    }

    func add(from: String, _ reaction: ReactionWire.RoomReaction, mine: Bool) {
        let t = now
        if state.add(from: from, reaction, mine: mine, now: t) { refresh(t) }
    }

    func clear() {
        fade?.cancel()
        state.clear()
        faces = [:]
    }

    private func refresh(_ t: TimeInterval) {
        faces = state.live(at: t)
        fade?.cancel()
        guard let next = state.nextFade(at: t) else { return }
        fade = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, next - t) * 1_000_000_000) + 20_000_000)
            guard !Task.isCancelled, let self else { return }
            self.refresh(self.now)
        }
    }
}
