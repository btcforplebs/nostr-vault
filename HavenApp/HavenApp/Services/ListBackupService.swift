import Foundation

/// The active account's list versions kept by the vault (its /lists relay),
/// for the List backups screens and the wipe banner. The copies of the
/// follow list saved on this device are FollowingBackupService's.
/// Twin of Android `ListBackupService.kt`.
@MainActor
final class ListBackupService: ObservableObject {
    static let shared = ListBackupService()

    enum State: Equatable { case idle, loading, loaded, unavailable }

    @Published private(set) var state: State = .idle
    /// Every kept version per list, newest first.
    @Published private(set) var groups: [ListHistory.Key: [ListVersion]] = [:]
    @Published private(set) var dismissed: Set<String>
    private var events: [String: NostrEvent] = [:]
    private(set) var author = ""

    private static let dismissedKey = "listWipeDismissed"

    private init() {
        dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? [])
    }

    /// Reads every kept version for the active account from the vault: its
    /// own, then the ones a moving-in import filed (`ListHistoryScan`).
    /// True when the vault answered.
    @discardableResult
    func load() async -> Bool {
        let config = ConfigService.shared.config
        let npub = config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
        guard let hex = Bech32.decode(npub)?.hexString else { state = .unavailable; return false }
        if author != hex { groups = [:]; events = [:]; importedIDs = [] }
        author = hex
        state = .loading
        guard let own = await read(hex, imported: false), author == hex else {
            if author == hex { state = .unavailable }
            return false
        }
        // No answer for the imported ones (an older vault): only the own.
        let imported = await read(hex, imported: true) ?? []
        guard author == hex else { return false }
        let ownIDs = Set(own.map(\.id))
        importedIDs = Set(imported.map(\.id)).subtracting(ownIDs)
        let found = own + imported.filter { importedIDs.contains($0.id) }
        events = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        groups = ListHistory.group(found.map(ListVersion.init), author: hex)
        state = .loaded
        return true
    }

    /// Reads the versions unless they are here for `pubkey` already.
    func loadIfNeeded(for pubkey: String) async {
        if state != .loaded || author != pubkey { await load() }
    }

    /// The ids of the versions an import filed: shown in the List backups
    /// screens, never judged by the wipe alarm (Tron, PR 1637/1639).
    private(set) var importedIDs: Set<String> = []

    /// One /lists read: the vault's own versions, or (`imported`) the ones an
    /// import filed (haven-go wantsImported). nil when the vault didn't answer.
    private func read(_ hex: String, imported: Bool) async -> [NostrEvent]? {
        var f: [String: Any] = ["authors": [hex], "kinds": ListShrinkRule.protectedKinds]
        if imported { f["#v"] = [ListHistoryScan.importedFilterValue] }
        // At the cap the vault cut the oldest, which may be a pinned list
        // from before a wipe (Tron, PR 1568): paged until every version is
        // read, not re-asked once per kind.
        return await VaultSocket.queryAll(path: "/lists", filter: f)
    }

    /// Lists in a fixed order: by kind, then name.
    var keys: [ListHistory.Key] { groups.keys.sorted() }

    /// Wipe alarms the newest version of each list the vault filed itself raises
    /// (ListWipeAlarmRule: a wipe, a swap or a drain, not by Nostr Vault on
    /// this device) that the person hasn't dismissed, newest first.
    var alarms: [(key: ListHistory.Key, alarm: ListWipeAlarmRule.Alarm)] {
        let own = OwnListEdits.ids()
        let imported = importedIDs
        return groups.compactMap { key, versions in
            ListWipeAlarmRule.alarm(ListHistoryScan.alarmInput(versions, imported: imported), own: own, dismissed: dismissed).map { (key, $0) }
        }
        .sorted { $0.alarm.after.createdAt > $1.alarm.after.createdAt }
    }

    /// "Keep the new list": this alarm is not shown again.
    func dismiss(afterID id: String) {
        dismissed.insert(id)
        UserDefaults.standard.set(Array(dismissed), forKey: Self.dismissedKey)
    }

    /// The ids whose alarm the person dismissed, for the watcher.
    static func dismissedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
    }

    /// The versions of `v`'s list the vault filed itself, newest first: what
    /// a restore or merge counts as held (an imported copy is not the vault's
    /// undo copy; web keepUndoCopy reads the same way).
    func vaultEvents(for v: ListVersion) -> [NostrEvent] {
        (groups[ListHistory.Key(kind: v.kind, d: v.d)] ?? []).filter { !importedIDs.contains($0.id) }.compactMap { events[$0.id] }
    }

    /// What restoring `old` would bring back and take away, against the
    /// newest list as fetched now.
    func preview(_ old: ListVersion) async -> Result<NostrService.ListRestorePreview, NostrService.ListRestoreError> {
        switch await NostrService.shared.currentList(like: old, vaultNewest: vaultEvents(for: old).first) {
        case .failure(let error): return .failure(error)
        case .success(let current):
            let now = current.map(ListVersion.init)
            let diff = ListHistory.diff(restoring: old, over: now)
            return .success(.init(current: current, comeBack: diff.comeBack, go: diff.go,
                                  replacesPrivate: ListHistory.replacesPrivatePart(old, current: now)))
        }
    }

    /// Restores `old` in one step, for a tap that already says what comes
    /// back (the Emoji page's Add back on a wiped set): the versions are read,
    /// the newest list fetched, then `restore` with its checks. Nil when done.
    func restoreWithPreview(_ old: ListVersion) async -> String? {
        await load()
        switch await preview(old) {
        case .failure(let error): return error.message
        case .success(let shown): return await restore(old, preview: shown)?.message
        }
    }

    /// Restores `old` after the person confirmed `preview`; nil when done,
    /// else why not (`.notSent`: no relay took it yet). The versions are read
    /// again afterwards.
    func restore(_ old: ListVersion, preview: NostrService.ListRestorePreview) async -> NostrService.ListRestoreError? {
        let error = await NostrService.shared.restoreList(old, shown: preview, vaultVersions: vaultEvents(for: old))
        // Once the versions are read again: the Blocked page and the blocks
        // this device keeps follow the restored block list.
        defer {
            if error == nil, old.kind == 10000, let restored = vaultEvents(for: old).first {
                NostrService.shared.applyOwnMuteList(restored)
            }
        }
        await load()
        return error
    }
}
