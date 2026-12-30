import SwiftUI

#if os(macOS)

/// The main window's rail: the iPad's and the web app's 68 pt rail, floating
/// on glass. Account on top, New Post under it (the web's place for it), the
/// sections with an icon over a small label, then Settings and the vault's
/// status at the foot. The selected section takes the accent colour, with no
/// fill behind it, as on both.
struct MacRail: View {
    @ObservedObject var configService: ConfigService
    @ObservedObject var relayManager: RelayProcessManager
    /// Connection count, read through relayManager; observed here so it stays live.
    @ObservedObject private var relayCounters = RelayCounters.shared
    /// The Messages item's dot: the unread total only.
    @ObservedObject private var dmUnread = DMUnreadBadge.shared
    @ObservedObject private var groupUnread = GroupUnreadBadge.shared
    /// A joined group's voice room is live: the Messages item's LIVE tag.
    @ObservedObject private var groupLive = GroupLiveBadge.shared
    @Binding var selectedTab: MenuBarView.Tab
    @ObservedObject private var web = WebSideStore.shared
    @Binding var settingsPaneRequest: SettingsView.SettingsTab?
    let onNewPost: () -> Void

    @State private var activeHex: String = ConfigService.shared.activeAccountHexPubkey

    var body: some View {
        VStack(spacing: 6) {
            MacGlassAccountMenu(
                configService: configService,
                avatarSize: 36,
                extraItems: [
                    ("View Profile", { selectedTab = .profile }),
                    ("App settings", { selectedTab = .settings }),
                    ("Vault Mesh", {
                        settingsPaneRequest = .devices
                        selectedTab = .settings
                    }),
                    ("Relay settings", {
                        settingsPaneRequest = .relays
                        selectedTab = .settings
                    }),
                ],
                compact: true
            )
            .padding(.top, 12)

            // None for a read-only sign-in: it can't sign a post.
            if configService.activeAccountCanSign {
                Button(action: onNewPost) {
                    Image(systemName: "square.and.pencil")
                        .font(.appSystem(size: 16, weight: .semibold))
                        .foregroundColor(.onAccent)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle().fill(LinearGradient(
                                colors: [.havenPurple, Color.havenPurple.opacity(0.72)],
                                startPoint: .top, endPoint: .bottom))
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("New Post (⌘N)")
                .accessibilityLabel("New Post")
                .padding(.top, 6)
            }

            Rectangle()
                .fill(Color.ink.opacity(0.10))
                .frame(width: 32, height: 1)
                .padding(.vertical, 6)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 2) {
                    MacRailItem(title: "Feed", selected: selectedTab == .feed) { selectedTab = .feed } icon: {
                        Image(systemName: "person.2.wave.2")
                    }
                    MacRailItem(title: "Messages", selected: selectedTab == .messages) { selectedTab = .messages } icon: {
                        // Unread messages dot here, not on the Vault (Logen 2026-12-02).
                        Image(systemName: "bubble.left.and.bubble.right")
                            .overlay(alignment: .topTrailing) {
                                if MessagesDot.isShown(dmUnread: dmUnread.count, groupUnread: groupUnread.any) {
                                    Circle().fill(Color.red).frame(width: 8, height: 8).offset(x: 3, y: -2)
                                        .accessibilityLabel(Text("Unread messages"))
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                LiveTabBadge(isShown: groupLive.any).offset(x: -10, y: -5)
                            }
                            .animation(.snappy, value: groupLive.any)
                    }
                    .messagesAnchor(.leading)
                    MacRailItem(title: "Profile", selected: selectedTab == .profile) { selectedTab = .profile } icon: {
                        // The live account picture: the zap flight lands here.
                        // The one picture, not all of NostrService: a feed load
                        // publishes hundreds of profiles (ProfilePictureReader).
                        ProfilePictureReader(pubkey: activeHex) { url in
                            AvatarView(url: url, pubkey: activeHex, size: 22)
                        }
                            .id(activeHex)
                            .overlay(Circle().stroke(selectedTab == .profile ? Color.havenPurple : .clear, lineWidth: 1.5))
                            .zapFlightOrigin()
                    }
                    // WoT and WoR, a button each (Logen 2026-12-30): the Mac
                    // has the room, so its pages have no flip.
                    ForEach(WebSide.allCases, id: \.self) { webItem($0) }
                    // The one Vault (MacVaultFold): Media, Emoji and the
                    // dashboard are its pages, as on the phone. It opens the
                    // Vault page you were last on.
                    MacRailItem(title: "Vault", selected: MacVaultFold.isVault(selectedTab)) {
                        selectedTab = MacVaultFold.pageTab()
                    } icon: {
                        Image(systemName: "lock.rectangle.stack")
                    }
                    // The Vault (VaultView): what the return pill's arrow points at.
                    .vaultAnchor(.leading)
                    if !MacVaultFold.foldsEmoji {
                        MacRailItem(title: "Emoji", selected: selectedTab == .emoji) { selectedTab = .emoji } icon: {
                            Image(systemName: "face.smiling")
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            MacRailItem(title: "Settings", selected: selectedTab == .settings) { selectedTab = .settings } icon: {
                Image(systemName: "gearshape")
            }

            statusFoot
                .padding(.bottom, 10)
        }
        .frame(width: MacShellLayout.railWidth)
        .macGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), fallback: .regularMaterial)
        .onReceive(ConfigService.shared.$activeAccountHexPubkey) { newHex in
            if activeHex != newHex { activeHex = newHex }
        }
    }

    /// One side of the WoT page. Lit only while that side is showing.
    private func webItem(_ side: WebSide) -> some View {
        let selected = selectedTab == .wot && web.side == side
        return MacRailItem(title: side.label, spoken: side.spoken, selected: selected) {
            web.show(side)
            selectedTab = .wot
        } icon: {
            WebSideIcon(side: side, size: 17, weight: selected ? .semibold : .regular)
        }
    }

    /// The vault's state as a dot and a word, as at the foot of the web rail.
    /// Opens the Vault Dashboard.
    private var statusFoot: some View {
        Button { selectedTab = .relay } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(MacVaultGlance.stateTint(relayManager))
                    .frame(width: 8, height: 8)
                    .shadow(color: MacVaultGlance.stateTint(relayManager).opacity(0.8), radius: 4)
                Text(MacVaultGlance.stateLabel(relayManager))
                    .font(.appSystem(size: 9, weight: .semibold))
                    .foregroundColor(Color.ink.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 58, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(MacVaultGlance.connections(relayManager).map { "Vault: \($0)" } ?? "Vault status")
        .accessibilityLabel("Vault \(MacVaultGlance.stateLabel(relayManager))")
        .onAppear { MacVaultGlance.refreshConnections(relayManager) }
    }
}

/// One rail section: a 20 pt icon over a 10 pt label. Accent when selected,
/// a soft fill under the pointer.
struct MacRailItem<Icon: View>: View {
    let title: String
    /// What VoiceOver and the tooltip say, when not the title.
    var spoken: String? = nil
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let icon: Icon

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon
                    .font(.appSystem(size: 19, weight: selected ? .semibold : .regular))
                    .frame(height: 24)
                Text(title)
                    .font(.appSystem(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? .accentText : Color.ink.opacity(0.72))
            .frame(width: 58, height: 52)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.ink.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(spoken ?? title)
        .accessibilityLabel(spoken ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#endif
