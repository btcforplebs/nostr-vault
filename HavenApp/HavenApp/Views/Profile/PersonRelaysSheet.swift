import SwiftUI

/// Relays, from the ••• menu on someone's profile: the relays they publish
/// to and read from, as their relay list (kind 10002, NIP-65) says. Shows
/// the cached list at once, then the newest one from their own relays and
/// the profile indexers. Android's twin is PersonRelaysSheet.kt.
struct PersonRelaysSheet: View {
    let pubkey: String
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [PersonRelayRow] = []
    @State private var looking = true
    @State private var copied: String?

    private var nostrService: NostrService { .shared }
    private var name: String { nostrService.profiles[pubkey]?.bestName ?? ProfileFormat.shortPubkey(pubkey) }
    private var publishes: [PersonRelayRow] { rows.filter(\.write) }
    private var readsOnly: [PersonRelayRow] { rows.filter { !$0.write } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if publishes.isEmpty {
                        Text(looking ? "Looking up their relay list…" : "\(name) hasn't published a relay list.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(publishes) { row($0) }
                } header: {
                    Text("Publishes to")
                } footer: {
                    Text("Where \(name)'s notes and profile go. Other apps read them here.")
                }
                if !readsOnly.isEmpty {
                    Section("Reads from") {
                        ForEach(readsOnly) { row($0) }
                    }
                }
            }
            .navigationTitle("Relays")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if looking {
                    ToolbarItem(placement: .cancellationAction) { ProgressView() }
                }
            }
        }
        .task { await load() }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func row(_ row: PersonRelayRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text(row.shown)
                .font(.appSystem(size: 14, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if copied == row.url {
                Text("Copied").font(.appSystem(size: 12)).foregroundColor(.secondary)
            } else if row.write && row.read {
                Text("also reads").font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button { copy(row.url) } label: { Label("Copy address", systemImage: "doc.on.doc") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Copy address") { copy(row.url) }
    }

    private func copy(_ url: String) {
        ProfileFormat.copy(url)
        copied = url
    }

    /// Cached first, then the newest list from their relays and the indexers.
    @MainActor
    private func load() async {
        show(write: nostrService.outboxRelays[pubkey] ?? [], read: nostrService.relayLists[pubkey] ?? [])
        let alsoAsk = RelayConfiguration.profileIndexerRelays + (nostrService.outboxRelays[pubkey] ?? [])
        let list = await nostrService.lookupNewestReplaceable(kind: 10002, for: pubkey, alsoAsk: alsoAsk).event
        if let list, list.pubkey == pubkey {
            let parsed = ProfileRepository.parseRelayListTags(list.tags)
            nostrService.applyRelayList(parsed, pubkey: pubkey, createdAt: list.created_at)
            show(write: parsed.write, read: parsed.inbox)
        }
        looking = false
    }

    private func show(write: [String], read: [String]) {
        let next = PersonRelayRows.rows(write: write, read: read)
        if !next.isEmpty || rows.isEmpty { rows = next }
    }
}
