import SwiftUI

/// Restore one kept version of a list: shows what comes back and what goes,
/// against the newest list fetched when this opens, and publishes only on
/// the tap. Used by the wipe banner and the versions page, for the vault's
/// versions and for follow lists from outside it (FollowListCopies).
struct ListRestoreView: View {
    let old: ListVersion
    /// Where `old` came from, when it isn't one of the vault's versions.
    var from: String? = nil
    @ObservedObject private var service = ListBackupService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var preview: NostrService.ListRestorePreview?
    /// A newer follow list only this device has (FollowListCopies.newerOnDevice).
    @State private var newerHere: ListVersion?
    @State private var problem: String?
    @State private var working = false
    @State private var done = false
    /// Restored in the vault, but no relay took it yet.
    @State private var unsent: UnsentList?
    /// People followed again one by one here; true once followed (taken
    /// back if it couldn't be saved), false while the follow list loads.
    @State private var refollowed: [String: Bool] = [:]
    @State private var refollowProblem: String?
    @State private var expanded: Set<String> = []

    private var name: String { ListShrinkRule.name(old.kind) }
    private var titles: ListVersionWording.Titles { ListVersionWording.titles(old.kind) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your \(name) from \(ListBackupFormat.date(old.createdAt)), \(from ?? ListVersionWording.savedBy(old)): \(ListVersionWording.count(old)).")
                    if done {
                        Label(FollowListCopies.restoredLine(replacedAList: preview?.current != nil), systemImage: "checkmark.circle.fill")
                            .foregroundColor(.havenOnline)
                    } else if let unsent {
                        UnsentListRow(list: unsent) { done = true }
                    } else if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Button("Try Again") {
                            self.problem = nil
                            preview = nil
                            Task { await load() }
                        }
                            .disabled(working)
                    } else if preview == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking your newest \(name)…").foregroundColor(.secondary)
                        }
                    }
                }
                if let preview, !done, unsent == nil {
                    if let newerHere {
                        Section {
                            Label(FollowListCopies.newerLine(newerHere, date: ListBackupFormat.date), systemImage: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                        }
                    }
                    if changesSomething, let line = ListVersionWording.replaces(preview.current.map(ListVersion.init), restoring: old, date: ListBackupFormat.date) {
                        Section { Text(line) }
                    }
                    if let refollowProblem {
                        Section { Label(refollowProblem, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange) }
                    } else if !refollowed.isEmpty {
                        Section { Text("To restore the whole list instead, close this and open it again.").foregroundColor(.secondary) }
                    }
                    changes(titles.back, preview.comeBack)
                    changes(titles.out, preview.go)
                    if preview.replacesPrivate {
                        Section {
                            Label("Your private items go back to the ones from \(ListBackupFormat.date(old.createdAt)). Private items added since then are removed.",
                                  systemImage: "lock.fill")
                                .foregroundColor(.orange)
                        }
                    }
                    if preview.comeBack.isEmpty && preview.go.isEmpty {
                        Section { Text(preview.replacesPrivate ? "Same public items as your newest \(name)." : "Same items as your newest \(name).").foregroundColor(.secondary) }
                    }
                }
            }
            .warmFormBackground()
            .formStyle(.grouped)
            .navigationTitle("Restore \(name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(done || unsent != nil ? "Done" : "Cancel") { dismiss() }
                }
                if !done && unsent == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Restore") { Task { await restore() } }
                            .disabled(preview == nil || working || problem != nil || !refollowed.isEmpty || (from != nil && !changesSomething))
                    }
                }
            }
        }
        .task { await load() }
        // A Re-follow that waited for the follow list has gone in.
        .onReceive(FeedService.shared.$followedPubkeys) { now in
            for hex in refollowed.filter({ !$0.value }).keys where now.contains(hex) { refollowed[hex] = true }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private var changesSomething: Bool {
        preview.map { !$0.comeBack.isEmpty || !$0.go.isEmpty || $0.replacesPrivate } ?? false
    }

    @ViewBuilder
    private func changes(_ title: String, _ items: Set<String>) -> some View {
        if !items.isEmpty {
            Section("\(title) (\(items.count))") {
                let all = expanded.contains(title)
                ForEach(items.sorted().prefix(all ? items.count : 50), id: \.self) { key in
                    HStack {
                        ListEntryLabel(key: key)
                        if title == titles.back, old.kind == 3, let hex = ListVersionWording.person(key) {
                            Spacer()
                            refollowButton(hex)
                        }
                    }
                }
                if items.count > 50, !all {
                    Button("Show \(items.count - 50) more") {
                        expanded.insert(title)
                        ListEntryLabel.loadPeople(items.sorted(), limit: items.count)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func refollowButton(_ hex: String) -> some View {
        if let sent = refollowed[hex] {
            Image(systemName: sent ? "checkmark.circle.fill" : "clock")
                .foregroundColor(sent ? .havenOnline : .secondary)
                .accessibilityLabel(sent ? "Following" : "Waiting")
        } else {
            Button("Re-follow") { refollow(hex) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(working)
        }
    }

    /// Follows one person again through the ordinary Follow, for the account
    /// this list belongs to.
    private func refollow(_ hex: String) {
        guard ConfigService.shared.activeAccountHexPubkey == old.pubkey else {
            refollowProblem = "This list belongs to another account. Switch to it first."
            return
        }
        refollowProblem = nil
        let name = NostrService.shared.profiles[hex]?.shownName ?? ListEntryLabel.shortNpub(hex)
        let result = FeedService.shared.followUser(hex) { reason in
            refollowed[hex] = nil
            refollowProblem = reason.message(follow: true)
            // This sheet may be closed by then.
            FollowActions.publishFailed(name, follow: true, subjects: [hex])(reason)
        }
        switch result {
        case .success, .failure(.alreadyFollowing): refollowed[hex] = true
        case .failure(.contactsNotLoaded), .failure(.listUnavailable): refollowed[hex] = false
        case .failure(.readOnly): refollowProblem = FollowPublishFailure.readOnly.message(follow: true)
        case .failure(.cannotUnfollowSelf): break
        }
    }

    private func load() async {
        // Read again now, as the vault's newest version counts too: without
        // its answer a newer list only it has would be replaced unseen.
        guard await service.load(), service.author == old.pubkey else {
            problem = service.author == old.pubkey
                ? "Your vault didn't answer, so your newest \(name) can't be checked. Nothing was changed. Try again in a moment."
                : "This list belongs to another account. Switch to it first."
            return
        }
        switch await service.preview(old) {
        case .success(let result):
            if old.kind == 3 {
                let backup = FollowingBackupService.shared, npub = FeedService.shared.currentSnapshotKey()
                backup.loadIfNeeded(forAccountKey: npub)
                // Not after an account switch: these would be the other's.
                guard Bech32.decode(npub)?.hexString == old.pubkey else {
                    problem = "This list belongs to another account. Switch to it first."
                    return
                }
                newerHere = FollowListCopies.newerOnDevice(
                    backup.copies(forAccountKey: npub).map { FollowListCopies.version($0, pubkey: old.pubkey) },
                    restoring: old, current: result.current.map(ListVersion.init))
            }
            preview = result
            ListEntryLabel.loadPeople(result.comeBack.sorted().prefix(50) + result.go.sorted().prefix(50))
        case .failure(let error): problem = error.message
        }
    }

    private func restore() async {
        guard let preview else { return }
        working = true
        defer { working = false }
        switch await service.restore(old, preview: preview) {
        case .notSent(let list): unsent = list
        case .refused(let message): problem = message
        case nil: done = true
        }
    }
}

/// How list versions read on screen.
enum ListBackupFormat {
    static func date(_ createdAt: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(createdAt)).formatted(date: .abbreviated, time: .shortened)
    }

    static func count(_ v: ListVersion) -> String {
        let n = ListShrinkRule.itemCount(v)
        if v.kind == 0 { return n == 1 ? "1 field" : "\(n) fields" }
        let base = n == 1 ? "1 item" : "\(n) items"
        return ListShrinkRule.encryptedKinds.contains(v.kind) && !v.content.isEmpty ? base + " + private items" : base
    }

    static func title(_ key: ListHistory.Key) -> String {
        let name = ListShrinkRule.name(key.kind)
        let titled = name.prefix(1).uppercased() + name.dropFirst()
        return key.d.isEmpty ? titled : "\(titled) “\(key.d)”"
    }
}
