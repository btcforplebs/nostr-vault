import Foundation

/// What each share card is publishing right now, so Discard can stop it, and
/// what it has put on the media servers, so Discard can take that back. The
/// card used to go away while its upload and post carried on.
@MainActor
final class ShareCardWork {
    typealias Fresh = UploadDeleteRule.FreshUpload

    private var running: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Files a card uploaded that no server had before, by hash.
    private var uploads: [String: [String: Fresh]] = [:]
    /// Deletes one file from the servers it went to.
    private let takeBack: @MainActor (String, Fresh) async -> Void

    init(takeBack: @escaping @MainActor (String, Fresh) async -> Void) { self.takeBack = takeBack }

    func start(_ id: String, _ work: @escaping @MainActor () async -> Void) {
        running[id]?.task.cancel()
        let token = UUID()
        let task = Task { [weak self] in
            await work()
            if self?.running[id]?.token == token { self?.running[id] = nil }
        }
        running[id] = (token, task)
    }

    /// `sha256` is about to go up for this card. A second try finds its own
    /// file there already, so the first word on a file stands.
    func uploading(_ id: String, sha256: String, fresh: Fresh) {
        if uploads[id]?[sha256] == nil { uploads[id, default: [:]][sha256] = fresh }
    }

    /// The post went out: its files are in use now.
    func posted(_ id: String) { uploads[id] = nil }

    /// Nothing more of it goes out (`ModePostPublisher` checks once signed).
    /// What did go up is deleted once the card's work has ended.
    @discardableResult
    func stop(_ id: String) -> Task<Void, Never> {
        let task = running.removeValue(forKey: id)?.task
        task?.cancel()
        return Task {
            await task?.value
            guard let mine = uploads.removeValue(forKey: id) else { return }
            for (sha256, fresh) in mine {
                // Another card is posting the same photo.
                guard !uploads.values.contains(where: { $0[sha256] != nil }) else { continue }
                await takeBack(sha256, fresh)
            }
        }
    }
}
