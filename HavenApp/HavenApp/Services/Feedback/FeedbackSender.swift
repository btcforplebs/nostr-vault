import Combine
import Foundation

/// Sends the feedback form as one ordinary private message (`DMService.sendDM`)
/// from the account in use, and follows it until a relay takes it or none does.
@MainActor
final class FeedbackSender: ObservableObject {
    @Published private(set) var progress: FeedbackProgress = .idle

    static let switchedAccount = "You switched account while this was sending. Open Messages on the account you sent it from to see if it went."
    static let notReady = "Messages is still opening for this account. Try again in a moment."

    private let recipient = FeedbackForm.recipient
    private var watch: AnyCancellable?
    /// The not-sent bubble of the last try. The next one takes its place.
    private var failedId: String?

    func send(_ text: String) {
        guard !progress.isBusy else { return }
        let messages = DMService.shared
        let account = ConfigService.shared.activeAccountHexPubkey
        guard !account.isEmpty, messages.loadedAccountPubkey == account else {
            progress = .failed(Self.notReady)
            return
        }
        progress = .signing
        watch = nil
        let lock = messages.sendLock(as: account)
        let before = Set(thread.map(\.id))
        Task {
            do {
                try await messages.sendDM(content: text, to: recipient, lock: lock)
            } catch {
                progress = .failed(error.localizedDescription)
                return
            }
            guard messages.mayGo(lock),
                  let id = thread.last(where: { $0.isFromMe && $0.content == text && !before.contains($0.id) })?.id else {
                progress = .failed(Self.switchedAccount)
                return
            }
            if let failedId { messages.removeFailed(failedId, in: recipient) }
            failedId = nil
            follow(id, account: account)
        }
    }

    private var thread: [DMMessage] {
        DMService.shared.conversations.first { $0.id == recipient }?.messages ?? []
    }

    private func follow(_ id: String, account: String) {
        // Read a turn later: the published value arrives before it is set, and
        // a failure's reason is written just after the failure itself.
        watch = DMService.shared.$conversations
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard DMService.shared.loadedAccountPubkey == account else {
                    finish(.failed(Self.switchedAccount))
                    return
                }
                let now = FeedbackProgress.of(id, in: thread)
                if case .failed = now { failedId = id }
                if now.isBusy { progress = now } else { finish(now) }
            }
    }

    private func finish(_ result: FeedbackProgress) {
        watch = nil
        progress = result
    }
}
