import Foundation

/// Keeps `outgoing` on this device (GroupUnsentStore), so "Not sent · Try
/// again" is still there after an account switch or a restart.
extension GroupService {
    /// Call after any change to `outgoing`.
    func keepUnsent() {
        GroupUnsentStore.save(GroupUnsentStore(outgoing.values.map { item in
            var failure: String?
            if case .failed(let why) = item.state { failure = why }
            return .init(id: item.id, ref: item.ref, text: item.text, createdAt: item.createdAt,
                         tags: item.tags, frame: item.frame, failure: failure)
        }), account: account)
    }

    /// `account`'s unsent messages as it left them. One still on its way then
    /// shows as not sent: its answer had nowhere to go.
    static func unsent(account: String) -> [String: Outgoing] {
        Dictionary(GroupUnsentStore.load(account: account).items.map {
            ($0.id, Outgoing(id: $0.id, ref: $0.ref, text: $0.text, createdAt: $0.createdAt, tags: $0.tags,
                             frame: $0.frame, state: .failed($0.failure ?? GroupUnsentStore.interrupted)))
        }, uniquingKeysWith: { $1 })
    }
}
