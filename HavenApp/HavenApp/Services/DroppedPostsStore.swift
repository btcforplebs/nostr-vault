import Foundation

/// Keeps `DroppedPosts` on disk and reads each one from this device's vault.
@MainActor
final class DroppedPostsStore: ObservableObject {
    static let shared = DroppedPostsStore()

    @Published private(set) var dropped: DroppedPosts {
        didSet {
            guard dropped != oldValue, let data = try? JSONEncoder().encode(dropped) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
    private static let key = "droppedPosts"
    private var reading = false

    private init() {
        dropped = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(DroppedPosts.self, from: $0) } ?? DroppedPosts()
    }

    /// The vault gave up on these (`DroppedPosts.id(in:)`).
    func heard(_ ids: [String]) {
        dropped.heard(ids, now: Date())
        readUnread()
    }

    /// Reads the ones still known by id only. The vault is running when it
    /// says it dropped one; after a restart the next start asks again.
    func readUnread() {
        let ids = Array(dropped.unread.keys)
        guard !ids.isEmpty, !reading else { return }
        reading = true
        Task {
            let events = await NostrService.shared.fetchEvents(
                filter: ["ids": ids], from: [ConfigService.shared.config.nostrURL], includeLoopback: true)
            reading = false
            dropped.read(events, now: Date())
            // More arrived while this read ran.
            if !Set(dropped.unread.keys).subtracting(ids).isEmpty { readUnread() }
        }
    }

    func seen(_ posts: [DroppedPost]) { dropped.seen(posts.map(\.id)) }

    /// Factory Reset: every account's, here and on disk.
    func forgetForReset() {
        dropped = DroppedPosts()
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
