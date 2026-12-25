import Foundation

/// What each share card is publishing right now, so Discard can stop it. The
/// card used to go away while its upload and post carried on.
@MainActor
final class ShareCardWork {
    private var running: [String: (token: UUID, task: Task<Void, Never>)] = [:]

    func start(_ id: String, _ work: @escaping @MainActor () async -> Void) {
        running[id]?.task.cancel()
        let token = UUID()
        let task = Task { [weak self] in
            await work()
            if self?.running[id]?.token == token { self?.running[id] = nil }
        }
        running[id] = (token, task)
    }

    /// Nothing more of it goes out (`ModePostPublisher` checks once signed).
    func stop(_ id: String) {
        running.removeValue(forKey: id)?.task.cancel()
    }
}
