import SwiftUI

/// List backups: every list the vault keeps old versions of for the active
/// account, one row each. The follows page also has the copies saved on this
/// device and Scan Relays (FollowCopiesSections), so its row is always here.
/// Twin of Android `ListBackupScreen.kt`.
struct ListBackupView: View {
    @ObservedObject private var service = ListBackupService.shared
    @ObservedObject private var config = ConfigService.shared
    @ObservedObject private var backup = FollowingBackupService.shared
    #if os(macOS)
    @State private var opened: Opened?

    private struct Opened: Identifiable {
        let key: ListHistory.Key
        var id: String { "\(key.kind):\(key.d)" }
    }
    #endif

    private var npub: String { FeedAccountKey.key(activeNpub: config.config.activeAccountNpub, ownerNpub: config.config.ownerNpub) }

    var body: some View {
        Form {
            Section {
                Text("Your vault keeps the last 20 versions of each of your lists, and the one from before a wipe. Pick a list to see its versions and restore one.")
                    .font(.appSubheadline)
                    .foregroundColor(.secondary)
            }
            if service.groups.isEmpty {
                Section {
                    switch service.state {
                    case .unavailable:
                        Text("Your vault didn't answer. Make sure it is running, then try again.").foregroundColor(.secondary)
                        Button("Try again") { Task { await service.load() } }
                    case .loaded:
                        Text("No list versions kept yet. They are kept from the next time a list changes.").foregroundColor(.secondary)
                    case .idle, .loading:
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your vault…") }
                    }
                }
            }
            Section("Lists") {
                ForEach(FollowListCopies.keys(service.keys), id: \.self) { key in
                    #if os(iOS)
                    NavigationLink(destination: ListVersionsView(key: key)) { row(key) }
                    #else
                    Button { opened = Opened(key: key) } label: {
                        HStack {
                            row(key)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.appCaption).foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #endif
                }
            }
        }
        .warmFormBackground()
        .formStyle(.grouped)
        .task(id: npub) {
            backup.loadIfNeeded(forAccountKey: npub)
            await service.load()
        }
        #if os(macOS)
        // The Mac's Settings has no navigation stack, so a NavigationLink row
        // did nothing there: the list opens as a sheet, on the Form (a sheet
        // on a Section's rows closes itself when there are two or more).
        .sheet(item: $opened) { list in
            NavigationStack {
                ListVersionsView(key: list.key)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { opened = nil } }
                    }
            }
            .frame(minWidth: 520, idealWidth: 600, minHeight: 460, idealHeight: 560)
        }
        #endif
    }

    private func row(_ key: ListHistory.Key) -> some View {
        let versions = service.groups[key] ?? []
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(ListBackupFormat.title(key))
                // The dashboard banner's rule too, so a list drained in steps
                // carries the triangle the banner warns about.
                if ListHistory.latestWipe(versions) != nil || service.alarms.contains(where: { $0.key == key }) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        .accessibilityLabel("Wiped")
                }
            }
            Text(detail(key, versions))
                .font(.appCaption)
                .foregroundColor(.secondary)
        }
    }

    private func detail(_ key: ListHistory.Key, _ versions: [ListVersion]) -> String {
        var parts: [String] = []
        if let newest = versions.first {
            parts = ["\(versions.count) \(versions.count == 1 ? "version" : "versions")", "last changed \(ListBackupFormat.date(newest.createdAt))"]
        }
        if key == FollowListCopies.key {
            let copies = backup.copies(forAccountKey: npub).count
            if copies > 0 { parts.append("\(copies) saved on this device") }
            if parts.isEmpty { parts = ["Scan your relays for older ones"] }
        }
        return parts.joined(separator: ", ")
    }
}
