import Combine
import Foundation

/// Whether any joined group's voice room is live (`GroupLive`), on its own
/// for the tab bar and rails like `GroupUnreadBadge`: the dock redraws only
/// when the answer flips, not on every group event. Reads the 39004s the
/// group metadata REQ already follows (GroupFrames.metadataFilters), so no
/// second subscription.
@MainActor
final class GroupLiveBadge: ObservableObject {
    static let shared = GroupLiveBadge()
    @Published private(set) var any = false

    func set(_ value: Bool) {
        if value != any { any = value }
    }
}

extension GroupService {
    /// Keeps `GroupLiveBadge` in step with the joined groups' 39004s.
    func followLiveBadge(into bag: inout Set<AnyCancellable>) {
        objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshLiveBadge() }
            .store(in: &bag)
        refreshLiveBadge()
    }

    func refreshLiveBadge() {
        GroupLiveBadge.shared.set(GroupLive.any(joined: entries.map(\.ref),
                                                participants: states.compactMapValues(\.voiceParticipants)))
    }
}
