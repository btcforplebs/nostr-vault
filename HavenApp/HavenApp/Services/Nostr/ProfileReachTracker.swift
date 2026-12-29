import Foundation

/// Collects the relay answers to one profile save (`ProfileReach`) and
/// reports once: when every relay it went to has answered, or after
/// `deadline` (a relay's own publish timeout is 10 s). Main thread only.
final class ProfileReachTracker {
    private var reach = ProfileReach()
    private var reported = false
    private let indexers: [String]
    private let onDone: (ProfileReach.Summary) -> Void
    /// Hears the relays asked and every answer, on every try and after `onDone`
    /// too (a follow list, RelayAnswers). Called at once, on the caller's thread.
    var onHeard: ((RelayAnswers.Heard) -> Void)?

    init(indexers: [String] = RelayConfiguration.profileIndexerRelays,
         onDone: @escaping (ProfileReach.Summary) -> Void) {
        self.indexers = indexers
        self.onDone = onDone
    }

    func begin(relays: [String], deadline: TimeInterval = 15) {
        onHeard?(.asked(relays))
        DispatchQueue.main.async { [self] in
            reach.begin(relays: relays)
            if reach.isComplete { finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { [self] in finish() }
        }
    }

    func record(relay: String, success: Bool, message: String) {
        onHeard?(.answer(relay: relay, success: success, message: message))
        DispatchQueue.main.async { [self] in
            if reach.record(relay: relay, success: success, message: message) { finish() }
        }
    }

    private func finish() {
        guard !reported else { return }
        reported = true
        onDone(reach.summary(indexers: indexers))
    }
}

/// The toast after a profile save says where it went (ProfileReach.message).
@MainActor
enum ProfileReachFeedback {
    static func show(_ summary: ProfileReach.Summary) {
        guard let message = ProfileReach.message(summary) else { return }
        ActionToastManager.shared.show(icon: message.warning ? "exclamationmark.triangle.fill" : "antenna.radiowaves.left.and.right",
                                       message: message.text,
                                       tone: message.warning ? .warning : .accent,
                                       seconds: 4)
    }

    nonisolated static func tracker() -> ProfileReachTracker {
        ProfileReachTracker { summary in Task { @MainActor in show(summary) } }
    }
}
