import Foundation

// Stand-ins for the app types RelayListSaver names but that cannot build here
// (the relays, the signer, the toast). The saver itself, its draft, plan and
// checks are the app's own; a test says what the relays send and signs.

/// The relays and the signer, as a test wants them.
@MainActor
enum RelayListSaverStub {
    /// What the relays send for an account's lists.
    static var published: [String: RelayDraft.Published] = [:]
    /// Runs as a lookup starts, before it answers.
    static var onLookup: (() -> Void)?
    static var lookups = 0
    static var said: [String] = []
    static var signed: [(account: String, tags: [[String]])] = []
    static var signedInboxes: [(account: String, relays: [String])] = []
    /// The signer's answers, given by `answer`; nil signs at once.
    static var waiting: [CheckedContinuation<Int64?, Never>]?

    static func reset() {
        (published, onLookup, lookups, said, signed, signedInboxes, waiting) = ([:], nil, 0, [], [], [], nil)
    }

    static func answer(_ at: Int64?) {
        let all = waiting ?? []
        waiting = []
        all.forEach { $0.resume(returning: at) }
    }

    fileprivate static func sign() async -> Int64? {
        guard waiting != nil else { return 1_000 }
        return await withCheckedContinuation { waiting?.append($0) }
    }
}

extension NostrService {
    @MainActor
    func lookupRelayLists(for account: String) async -> RelayDraft.Published {
        RelayListSaverStub.lookups += 1
        RelayListSaverStub.onLookup?()
        await Task.yield()
        return RelayListSaverStub.published[account] ?? RelayDraft.Published()
    }

    @MainActor
    func publishRelayListTags(_ tags: [[String]], signAsNpub npub: String?, fromDeviceLists: Bool, over: Int64?) async -> Int64? {
        RelayListSaverStub.signed.append((npub ?? "", tags))
        return await RelayListSaverStub.sign()
    }

    @MainActor
    func publishDMRelays(_ relays: [String], for account: String, over: Int64?) async -> Int64? {
        RelayListSaverStub.signedInboxes.append((account, relays))
        return await RelayListSaverStub.sign()
    }
}

enum DesktopVaultListEdit {
    @MainActor private static let queue = ListEditQueue()
    static func inTurn(_ edit: @escaping @MainActor () async -> Void) {
        Task { @MainActor in await queue.run(edit) }
    }
}

enum SearchRelaySettings {
    static var relays: [String] = []
}

@MainActor
final class ActionToastManager {
    enum Tone { case error }
    static let shared = ActionToastManager()
    func show(icon: String, message: String, tone: Tone, seconds: Double) { RelayListSaverStub.said.append(message) }
}

extension RelayProcessManager {
    func applySavedConfig(_ config: HavenConfig) {}
}
