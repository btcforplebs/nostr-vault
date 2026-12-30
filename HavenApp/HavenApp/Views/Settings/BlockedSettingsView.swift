import SwiftUI

struct BlockedSettingsView: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var nostrService = NostrService.shared
    
    @State private var searchInput = ""
    @State private var isSearching = false
    /// Block Someone's choice: in the list's encrypted part instead of its
    /// public tags.
    @State private var blockPrivately = false
    /// Bumped when the mute list's private part is reopened, which the
    /// config doesn't publish.
    @State private var privateRevision = 0
    /// Both lists start closed each time the page opens, so blocked people's
    /// pictures stay out of sight until you ask for them.
    @State private var publicOpen = false
    @State private var privateOpen = false

    /// Public blocks (the mute list's `p` tags) and private ones (its
    /// encrypted part), as two lists.
    var sections: BlockedPeople.Sections {
        _ = privateRevision
        let active = configService.config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNpub = active.isEmpty ? configService.config.ownerNpub : active
        // Same source as the dashboard's "N people blocked" count
        // (ConfigService.blockedHexPubkeys): the owner's legacy blacklist
        // counts until a per-account list exists, plus the private blocks.
        let listed = configService.config.publicBlocks(of: targetNpub)
        let privateNpubs = ProfileRepository.hexKeysToNpubs(
            MuteListStore.shared.privatePubkeys(forAccount: targetNpub).sorted())
        return BlockedPeople.sections(publicBlocks: listed, privateBlocks: privateNpubs) {
            Bech32.decode($0)?.hexString.lowercased() ?? $0.lowercased()
        }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("npub1...", text: $searchInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    Button("Block") {
                        if let npub = NpubValidation.typedNpub(searchInput) {
                            if blockPrivately {
                                configService.blockPrivately(npub)
                            } else {
                                configService.blockProfile(npub)
                            }
                            searchInput = ""
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(NpubValidation.typedNpub(searchInput) == nil)
                }
                Toggle("Block privately", isOn: $blockPrivately)
            } header: {
                Text("Block Someone").settingInfo(.accountBlocked)
            } footer: {
                Text(blockPrivately
                     ? "Only you will see this block. It is encrypted in your block list and shows once your relays have it."
                     : "Anyone can see this block in your block list.")
            }

            let lists = sections
            Section {
                blockedList("Public", lists.publicBlocks, isOpen: $publicOpen, empty: "No public blocks.")
            } footer: {
                Text("Anyone can see these in your block list.")
            }

            Section {
                blockedList("Private", lists.privateBlocks, isOpen: $privateOpen, empty: "No private blocks.")
            } footer: {
                Text("Only you can see these. They are encrypted in your block list.")
            }
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
            privateRevision += 1
        }
        .onDisappear {
            publicOpen = false
            privateOpen = false
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// One row with the count that opens and closes the list. The people are
    /// only built while it is open, so a closed list loads no pictures.
    @ViewBuilder
    private func blockedList(_ title: String, _ npubs: [String], isOpen: Binding<Bool>, empty: String) -> some View {
        if npubs.isEmpty {
            Text("\(title) · 0")
                .accessibilityLabel("\(title), 0 blocked")
                // The next block starts a closed list, even if this one was open.
                .onAppear { isOpen.wrappedValue = false }
            Text(empty).foregroundColor(.secondary)
        } else {
            Button {
                withAnimation { isOpen.wrappedValue.toggle() }
            } label: {
                HStack {
                    Text("\(title) · \(npubs.count)")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(npubs.count) blocked")
            .accessibilityValue(isOpen.wrappedValue ? "Open" : "Closed")
            if isOpen.wrappedValue {
                blockedRows(npubs)
            }
        }
    }

    private func blockedRows(_ npubs: [String]) -> some View {
        ForEach(npubs, id: \.self) { npub in
            let hex = Bech32.decode(npub)?.hexString ?? ""
            let profile = nostrService.profiles[hex]
            let displayName = profile?.bestName ?? String(npub.prefix(12)) + "..."

            HStack {
                AvatarView(url: profile?.pictureURL, pubkey: hex, size: 32)
                VStack(alignment: .leading) {
                    Text(displayName).fontWeight(.semibold)
                    Text(npub).font(.appSystem(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Unblock") {
                    configService.unblockProfile(npub)
                }.foregroundColor(.red)
            }
        }
    }
}
