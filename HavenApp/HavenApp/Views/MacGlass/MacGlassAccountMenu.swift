import SwiftUI
import Combine

#if os(macOS)

/// The compact avatar + name account switcher, for the vault panel and the
/// top of the glass sidebar.
///
/// NSMenu-backed (`Menu`), so it renders outside the panel and survives the
/// panel resigning key, which a `.popover` would not. `.button` + `.plain`,
/// not `.borderlessButton`: the borderless style hands the label to an
/// NSPopUpButton, which drops the avatar's frame and clip.
struct MacGlassAccountMenu: View {
    @ObservedObject var configService: ConfigService
    /// The accounts' names and pictures, not all of NostrService: a feed load
    /// publishes hundreds of profiles, and this sits in the rail on every page.
    @State private var looks: [String: AccountLook] = [:]
    @ObservedObject private var unreadStore = AccountUnreadStore.shared
    // Shows pictures the window already cached; starts no loads.
    @ObservedObject private var accountAvatars = AccountMenuAvatars.shared

    var avatarSize: CGFloat = 22
    /// Extra rows shown above the accounts (the sidebar's settings shortcuts).
    var extraItems: [(title: String, action: () -> Void)] = []
    /// Picture only, for the 68 pt rail: no name and no chevron.
    var compact = false

    @State private var activeHex: String = ConfigService.shared.activeAccountHexPubkey

    private var isOwner: Bool {
        configService.config.activeAccountNpub
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasMultipleAccounts: Bool { configService.allAccountNpubs.count > 1 }

    private var accountName: String {
        look(activeHex)?.name ?? (isOwner ? "Owner" : "User")
    }

    var body: some View {
        Group {
            if hasMultipleAccounts || !extraItems.isEmpty {
                Menu {
                    ForEach(Array(extraItems.enumerated()), id: \.offset) { _, item in
                        Button(item.title, action: item.action)
                    }
                    if !extraItems.isEmpty && hasMultipleAccounts { Divider() }
                    if hasMultipleAccounts {
                        ForEach(configService.allAccountNpubs, id: \.self) { npub in
                            row(npub: npub)
                        }
                    }
                } label: {
                    label
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Account")
                .accessibilityValue(accountName)
            } else {
                label
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Signed in as \(accountName)")
            }
        }
        .onReceive(ConfigService.shared.$activeAccountHexPubkey) { newHex in
            if activeHex != newHex { activeHex = newHex }
        }
        .onReceive(AccountLook.looks(hexes: accountHexes)) { if looks != $0 { looks = $0 } }
    }

    /// Before the first receive, read the service once (not observed).
    private func look(_ hex: String) -> AccountLook? {
        looks[hex] ?? NostrService.shared.profiles[hex].map { AccountLook(name: $0.bestName, pictureURL: $0.pictureURL) }
    }

    /// The active account and every signed-in one.
    private var accountHexes: [String] {
        [activeHex] + configService.allAccountNpubs.compactMap { Bech32.decode($0)?.hexString }
    }

    private var label: some View {
        HStack(spacing: 8) {
            AvatarView(
                url: look(activeHex)?.pictureURL,
                pubkey: activeHex,
                size: avatarSize
            )
            .id(activeHex)
            .overlay(Circle().stroke(Color.havenPurple.opacity(isOwner ? 0.4 : 0.8), lineWidth: isOwner ? 1.5 : 2))

            if !compact {
                Text(accountName)
                    .font(.appSystem(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }

            if !compact, hasMultipleAccounts || !extraItems.isEmpty {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.appSystem(size: 9))
                    .foregroundColor(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func row(npub: String) -> some View {
        let rowIsOwner = npub == configService.config.ownerNpub
        let activeNpub = configService.config.activeAccountNpub
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isActive = activeNpub.isEmpty ? rowIsOwner : npub == activeNpub
        let hex = Bech32.decode(npub)?.hexString ?? ""
        let profile = look(hex)
        AccountMenuItem(
            npub: npub,
            name: profile?.name
                ?? (rowIsOwner ? "Owner" : AccountSwitcherIdentity.shortNpub(npub)),
            pictureURL: profile?.pictureURL,
            isActive: isActive,
            unread: unreadStore.count(npub: npub)
        ) {
            configService.switchActiveAccount(to: npub)
        }
    }
}

/// What the account menu shows of one account's profile.
struct AccountLook: Equatable {
    let name: String
    let pictureURL: URL?

    @MainActor static func looks(hexes: [String]) -> AnyPublisher<[String: AccountLook], Never> {
        NostrService.shared.$profiles
            .map { profiles in
                var out: [String: AccountLook] = [:]
                for hex in hexes {
                    if let p = profiles[hex] { out[hex] = AccountLook(name: p.bestName, pictureURL: p.pictureURL) }
                }
                return out
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}

#endif
