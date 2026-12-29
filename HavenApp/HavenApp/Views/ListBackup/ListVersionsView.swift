import SwiftUI

/// Every kept version of one list, newest first: which app saved it, when,
/// how big it was and what it changed against the one before, with the wipe
/// flagged. On top, the two ways back explained: tap a version to restore
/// it, or merge old versions into the list now (Logen 2026-11-02). Twin of
/// Android `ListVersionsPage.kt` and web `RecoverListPage.jsx`.
struct ListVersionsView: View {
    let key: ListHistory.Key
    @ObservedObject private var service = ListBackupService.shared
    @ObservedObject private var config = ConfigService.shared
    @StateObject private var scan = FollowListScan()
    @State private var restoring: Restoring?
    @State private var merging = false

    private struct Restoring: Identifiable {
        let old: ListVersion
        /// Where a copy from outside the vault came from.
        var from: String?
        var id: String { old.id }
    }

    private var isFollows: Bool { key == FollowListCopies.key }
    private var npub: String { FeedAccountKey.key(activeNpub: config.config.activeAccountNpub, ownerNpub: config.config.ownerNpub) }
    private var pubkey: String { Bech32.decode(npub)?.hexString ?? "" }
    private var versions: [ListVersion] { service.groups[key] ?? [] }
    private var canMerge: Bool { ListVersionMerge.canMerge(key.kind) && versions.count >= 2 }

    var body: some View {
        Form {
            if versions.count >= 2 {
                Section("Bring back an old version") {
                    Text(ListVersionWording.restoreExplainer)
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                    if canMerge {
                        Button { merging = true } label: { mergeEntry }
                            .buttonStyle(.plain)
                    }
                }
            }
            Section {
                if versions.isEmpty { noVersions }
                let flagged = ListWipeAlarmRule.flagged(versions, own: OwnListEdits.ids())
                ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                    Button { if index > 0 { restoring = Restoring(old: version) } } label: { row(version, index: index, flagged: flagged) }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                }
            } header: {
                Text("Versions")
            } footer: {
                Text("Restoring signs the old version again as a new list. Your vault keeps the one it replaces.")
            }
            if isFollows {
                FollowCopiesSections(npub: npub, pubkey: pubkey, held: Set(versions.map(\.id)), scan: scan) {
                    restoring = Restoring(old: $0, from: $1)
                }
            }
        }
        .warmFormBackground()
        .formStyle(.grouped)
        .navigationTitle(ListBackupFormat.title(key))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: npub) {
            if isFollows {
                if scan.pubkey != pubkey { scan.reset() }
                FollowingBackupService.shared.loadIfNeeded(forAccountKey: npub)
            }
            await service.loadIfNeeded(for: pubkey)
        }
        .onDisappear { scan.stop() }
        .sheet(item: $restoring) { ListRestoreView(old: $0.old, from: $0.from) }
        .sheet(isPresented: $merging) { ListMergeView(key: key) }
    }

    @ViewBuilder
    private var noVersions: some View {
        switch service.state {
        case .unavailable:
            Text("Your vault didn't answer. Make sure it is running, then try again.").foregroundColor(.secondary)
            Button("Try again") { Task { await service.load() } }
        case .loaded:
            Text("Your vault has no versions of this list yet.").foregroundColor(.secondary)
        case .idle, .loading:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your vault…") }
        }
    }

    private var mergeEntry: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.merge")
                .font(.appSystem(size: 17, weight: .semibold))
                .foregroundColor(.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text("Merge old versions").foregroundColor(.primary)
                Text(ListVersionWording.mergeExplainer(key.kind))
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func row(_ version: ListVersion, index: Int, flagged: Set<String>) -> some View {
        let older = index + 1 < versions.count ? versions[index + 1] : nil
        let wiped = flagged.contains(version.id) || (older.map { ListShrinkRule.shrank($0, version) } ?? false)
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(ListVersionWording.app(version)), \(ListBackupFormat.date(version.createdAt))")
                    if index == 0 { Text("Now").font(.appCaption).foregroundColor(.secondary) }
                }
                Text(ListVersionWording.detail(version, older: older))
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                if wiped {
                    Label(ListVersionWording.wipedFlag, systemImage: "exclamationmark.triangle.fill")
                        .font(.appCaption.weight(.semibold))
                        .foregroundColor(.orange)
                }
            }
            Spacer()
            if index > 0 {
                Text("Restore").font(.appSystem(size: 13, weight: .semibold)).foregroundColor(.accentColor)
            }
        }
        .contentShape(Rectangle())
    }
}
