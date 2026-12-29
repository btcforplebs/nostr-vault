import SwiftUI

/// On the follows page of List backups, under the vault's own versions: the
/// copies this device saved and Scan Relays. Either can hold a list the vault
/// never had. A tap opens the same Restore as a vault version.
struct FollowCopiesSections: View {
    /// The account whose page this is.
    let npub: String
    let pubkey: String
    /// The ids the vault keeps, shown above already.
    let held: Set<String>
    @ObservedObject var scan: FollowListScan
    /// Restore `version`; the words say where it came from.
    let restore: (ListVersion, String) -> Void
    @ObservedObject private var backup = FollowingBackupService.shared

    var body: some View {
        saved
        relays
    }

    private var saved: some View {
        let copies = Array(backup.copies(forAccountKey: npub).reversed())
        let versions = copies.map { FollowListCopies.version($0, pubkey: pubkey) }
        return Section {
            if copies.isEmpty {
                Text("No copies saved on this device yet.").foregroundColor(.secondary)
            }
            ForEach(Array(copies.enumerated()), id: \.element.id) { index, copy in
                row(versions[index], older: index + 1 < versions.count ? versions[index + 1] : nil,
                    title: ListBackupFormat.date(versions[index].createdAt), from: "saved on this device")
                    #if os(macOS)
                    // `.onDelete` is swipe-only, and Mac rows don't swipe.
                    .contextMenu {
                        Button("Delete Copy", role: .destructive) { backup.deleteSnapshot(id: copy.id, forAccountKey: npub) }
                    }
                    #endif
            }
            .onDelete { offsets in
                for id in offsets.map({ copies[$0].id }) { backup.deleteSnapshot(id: id, forAccountKey: npub) }
            }
        } header: {
            Text("Saved on this device").settingInfo(.accountFollowingBackup)
        } footer: {
            Text("A copy is saved each time your follow list changes. The last \(FollowingSnapshotStore.maxSnapshots) are kept.")
        }
    }

    private var relays: some View {
        let mine = scan.pubkey == pubkey ? scan.found : []
        let new = mine.filter { !held.contains($0.id) }
        return Section {
            ForEach(new) { version in
                row(version, older: nil, title: "\(ListVersionWording.app(version)), \(ListBackupFormat.date(version.createdAt))",
                    from: "found on your relays")
            }
            if scan.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking \(scan.asked) \(scan.asked == 1 ? "relay" : "relays")…").foregroundColor(.secondary)
                }
            } else if scan.finished, scan.pubkey == pubkey {
                Text(FollowListCopies.scanSummary(found: mine.count, held: mine.count - new.count,
                                                  answered: scan.answered, asked: scan.asked))
                    .foregroundColor(.secondary)
            }
            Button { scan.start(pubkey: pubkey) } label: {
                Label(scan.finished ? "Rescan Relays" : "Scan Relays", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(scan.running)
        } header: {
            Text("On your relays")
        } footer: {
            Text("Looks for older follow lists your relays still have.")
        }
    }

    private func row(_ version: ListVersion, older: ListVersion?, title: String, from: String) -> some View {
        Button { restore(version, from) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(ListVersionWording.detail(version, older: older))
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("Restore").font(.appSystem(size: 13, weight: .semibold)).foregroundColor(.accentColor)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
