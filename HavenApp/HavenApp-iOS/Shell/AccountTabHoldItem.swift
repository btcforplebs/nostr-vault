import SwiftUI

// MARK: - Account Switcher Hold Picker

/// The avatar in the dock: tap runs `primary`; press and hold briefly, or
/// slide a little, and the accounts open in the dock's own hold menu
/// (`DockHoldMenu`), the same rows and timing as Feed and Vault, but
/// centered on screen, growing up from the middle button. Slide onto
/// an account and let go to switch to it. Above the accounts, then a
/// divider: App settings and Mesh settings (Logen 2026-11-06) and Relay
/// settings (A-O11), so the menu opens with one account too.
///
/// The menu is drawn by `DockHoldMenuOverlay` over the whole screen, not
/// hosted on the button, so switching (which rebuilds every account-scoped
/// view, this button included) has no lifted snapshot to animate back.
struct AccountTabHoldItem<Label: View>: View {
    @ObservedObject var configService: ConfigService
    /// Not observed: the rows are built from it when a hold lands. Watching
    /// it rebuilt the button on every profile batch (dock perf review
    /// 2026-11-29 #1); only the accounts' names stay live, for VoiceOver.
    let nostrService: NostrService
    @ObservedObject private var accountNames = DockAccountNames.shared
    let primary: () -> Void
    /// On the Duo's side rail: the menu opens beside the picture, and a tap
    /// opens it too (the rail's picture has no other tap).
    var onRail = false
    @ViewBuilder let label: () -> Label

    @ObservedObject private var unreadStore = AccountUnreadStore.shared

    var body: some View {
        DockHoldButton(onTap: primary, entries: entries, onPick: pick, centered: !onRail,
                       beside: onRail, tapOpensMenu: onRail, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(onRail ? "Accounts" : "Profile")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Hold for your accounts and settings")
            .accessibilityAction { primary() }
            .accessibilityActions {
                ForEach(entries()) { entry in
                    Button(ProfileMenuSettings(rawValue: entry.id) == nil ? "Switch to \(entry.title)" : entry.title) {
                        pick(entry.id)
                    }
                }
            }
    }

    /// Drawn bottom-up, so the settings rows go last: on screen they sit at
    /// the top, App settings, Dock settings, Mesh settings, Relay settings,
    /// Mesh browser, then a divider,
    /// then the accounts.
    private func entries() -> [DockHoldEntry] {
        accountEntries() + (onRail ? ProfileMenuSettings.railCases : ProfileMenuSettings.allCases).reversed().map { $0.entry }
    }

    private func accountEntries() -> [DockHoldEntry] {
        let ownerNpub = configService.config.ownerNpub
        let currentNpub = configService.config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        return configService.allAccountNpubs.map { npub in
            let isOwner = npub == ownerNpub
            let isCurrent = currentNpub.isEmpty ? isOwner : npub == currentNpub
            let hex = Bech32.decode(npub)?.hexString ?? ""
            let profile = nostrService.profiles[hex]
            return DockHoldEntry(
                id: npub,
                title: profile?.bestName ?? (isOwner ? "Owner" : AccountSwitcherIdentity.shortNpub(npub)),
                symbol: "person.crop.circle",
                isCurrent: isCurrent,
                // The active account's news is on its own Vault tab.
                hasNews: !isCurrent && unreadStore.count(npub: npub) > 0,
                subtitle: AccountSwitcherIdentity.shortNpub(npub),
                avatarHex: hex,
                avatarURL: profile?.pictureURL
            )
        }
    }

    private func pick(_ id: String) {
        if let page = ProfileMenuSettings(rawValue: id) {
            ProfileMenuSheets.shared.show(page)
        } else {
            configService.switchActiveAccount(to: id)
        }
    }
}

// MARK: - Settings rows

/// App settings, Mesh settings, Relay settings and the Mesh browser, above
/// the accounts in the profile picture's menus (the dock's hold menu and the
/// iPad rail's list).
enum ProfileMenuSettings: String, CaseIterable, Identifiable {
    case app = "menu.appSettings"
    /// The dock's screens and their order (`DockSettingsView`), which has its
    /// own host (`dockSettings()`).
    case dock = "menu.dockSettings"
    case mesh = "menu.meshSettings"
    /// Relays page plan A-O11: Settings › Relays as a sheet (`RelaysSheet`).
    case relays = "menu.relaySettings"
    /// The in-app browser, blank, for `.fips` sites (Logen 2026-12-15). Not
    /// a sheet: `ProfileMenuSheets.show` opens the browser itself.
    case browser = "menu.meshBrowser"

    /// A side rail's menus: no dock there, and the rail has its own Edit.
    static let railCases = allCases.filter { $0 != .dock }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: "App settings"
        case .dock: DockSettingsView.title
        case .mesh: "Vault Mesh"
        case .relays: "Relay settings"
        case .browser: "Mesh browser"
        }
    }

    var symbol: String {
        switch self {
        case .app: "gearshape"
        case .dock: "dock.rectangle"
        case .mesh: "point.3.filled.connected.trianglepath.dotted"
        case .relays: "antenna.radiowaves.left.and.right"
        case .browser: "safari"
        }
    }

    /// The dock menu row; the lowest settings row carries the divider above
    /// the accounts.
    var entry: DockHoldEntry {
        DockHoldEntry(id: rawValue, title: title, symbol: symbol, dividerBelow: self == Self.allCases.last)
    }
}

/// Which settings screen the profile picture's menu opened. One host
/// (`profileMenuSheets()`, on the tab view) presents it, so a pick from the
/// dock or the rail opens the same sheet the Profile tab's buttons do.
@MainActor
final class ProfileMenuSheets: ObservableObject {
    static let shared = ProfileMenuSheets()
    @Published var open: ProfileMenuSettings?

    /// A pick from the dock or the rail: the browser opens full screen, the
    /// settings pages as this host's sheet.
    func show(_ page: ProfileMenuSettings) {
        if page == .browser {
            InAppBrowser.openMeshBrowser()
        } else if page == .dock {
            DockLayoutStore.shared.isEditing = true
        } else {
            open = page
        }
    }
}

private struct ProfileMenuSheetsHost: ViewModifier {
    @ObservedObject private var sheets = ProfileMenuSheets.shared
    let cameraStripWidth: CGFloat

    func body(content: Content) -> some View {
        content.sheet(item: $sheets.open) { page in
            Group {
            switch page {
            case .app:
                NavigationStack {
                    SettingsView()
                        .environmentObject(RelayProcessManager.shared)
                        .environmentObject(ConfigService.shared)
                        .environmentObject(NostrService.shared)
                        .environmentObject(StatsService.shared)
                        .navigationTitle("Settings")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { MediaServersLeaveGuard.leaveSettings { sheets.open = nil } }
                                    .foregroundColor(.accentText)
                            }
                        }
                }
            case .mesh:
                DevicesSheet(onClose: { sheets.open = nil })
                    .environmentObject(ConfigService.shared)
            case .relays:
                RelaysSheet()
                    .environmentObject(ConfigService.shared)
            case .browser, .dock:
                // Opened by `show`, never as a sheet.
                EmptyView()
            }
            }
            .modifier(CameraStripSheet(stripWidth: cameraStripWidth))
        }
    }
}

extension View {
    /// Presents App settings, Mesh settings or Relay settings when the profile picture's menu picks one.
    /// `cameraStripWidth`: the iPhone Duo's camera strip on the right, 0 elsewhere.
    func profileMenuSheets(cameraStripWidth: CGFloat) -> some View {
        modifier(ProfileMenuSheetsHost(cameraStripWidth: cameraStripWidth))
    }
}

/// On the iPhone Duo a sheet is as wide as the screen, so its page ran on
/// under the clock in the camera strip on the right. There the sheet gets
/// the app's own column edge: the page keeps left of the strip (its safe
/// area) and a hairline marks where the strip starts, as the rail's edge
/// does on the main screens, so the clock sits in its strip, not on the
/// page. (The sheet's own surface can't be cleared: iOS 27 keeps a layer
/// under `presentationBackground`.) Elsewhere (`stripWidth` 0) unchanged.
struct CameraStripSheet: ViewModifier {
    let stripWidth: CGFloat

    /// The page's cards keep this far off the strip, as the feed's do off the rail.
    static let edgeGap: CGFloat = 16

    func body(content: Content) -> some View {
        if stripWidth > 0 {
            content
                // A list's margin here replaces the safe area rather than
                // adding to it, so it is the strip plus the gap.
                .contentMargins(.trailing, stripWidth + Self.edgeGap, for: .scrollContent)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.ink.opacity(0.08))
                        .frame(width: 1)
                        .ignoresSafeArea(edges: .vertical)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        } else {
            content
        }
    }
}
