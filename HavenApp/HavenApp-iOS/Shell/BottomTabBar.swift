import SwiftUI
import UIKit

// MARK: - Dedicated Bottom Tab Bar

struct BottomTabBar: View {
    @Binding var selectedTab: Int
    @Binding var messagesPath: NavigationPath
    @Binding var profilePath: NavigationPath
    @Binding var mediaPath: NavigationPath
    @Binding var relayPath: NavigationPath

    @ObservedObject var configService: ConfigService
    @ObservedObject var relayManager: RelayProcessManager
    /// The news dot, read through relayManager; observed here so it stays live.
    @ObservedObject private var vaultNews = VaultNewsState.shared
    /// Not observed: the dock shows only the active picture from it
    /// (`DockActiveAvatar`). Watching it rebuilt the bar on every profile
    /// batch (dock perf review 2026-11-29 #1).
    let nostrService: NostrService
    @ObservedObject private var activeAvatar = DockActiveAvatar.shared
    /// The unread total only: observing all of DMService redrew the bar on
    /// every change to any conversation (Messages perf review 2026-11-28 #2).
    @ObservedObject private var dmUnread = DMUnreadBadge.shared
    /// Any group unread, on its own for the same reason (`GroupUnreadBadge`).
    @ObservedObject private var groupUnread = GroupUnreadBadge.shared
    /// A joined group's voice room is live: the Messages tab's LIVE tag (`GroupLiveBadge`).
    @ObservedObject var groupLive = GroupLiveBadge.shared
    /// Not observed: only handed to the Feed tab and its triple-tap. Watching
    /// it rebuilt the bar on every live note (dock perf review 2026-11-29 #1).
    let feedService: FeedService
    /// The dock's screens, in the order you set.
    @ObservedObject private var dockLayout = DockLayoutStore.shared
    /// iPad landscape: the same items stacked down a slim sidebar, no fold.
    var vertical = false
    /// The rail sits on the window's right edge (the open folding iPhone),
    /// so its rule goes on its left.
    var railOnRight = false
    /// Any side rail on the window's right edge (`ShellLayout.dockRailOnRight`):
    /// the iPad in landscape too, whose rail keeps plain taps.
    var dockRailOnRight = false

    /// Scroll-linked fold, 0 = full tab bar, 1 = avatar + compose capsule.
    private var chrome: ChromeCollapse { .shared }
    @Environment(\.colorScheme) private var scheme

    private var activeHex: String { configService.activeAccountHexPubkey }

    var body: some View {
        Group {
            // The floating dock sits over the trust globe on WoT and the river on Relays, dark in every mode.
            if vertical { sidebar } else { dock.environment(\.colorScheme, selectedTab == 3 || showsRelays ? .dark : scheme) }
        }
        // Reading DMs lowers what the dashboard saw, so the next one dots.
        .onChange(of: dmUnread.count) { _, unread in
            let seen = VaultNewsDot.seen(relayManager.dmUnreadSeen, afterUnread: unread)
            if seen != relayManager.dmUnreadSeen { relayManager.dmUnreadSeen = seen }
        }
    }

    /// iPad landscape: a slim rail on the left edge, full height, like the
    /// web's icon rail. Your account picture on top (a tap lists your
    /// accounts), then the sections and your pinned favourites in the order
    /// you set (`SpaceLayoutStore`), and Edit at the bottom. Plain taps only
    /// on the iPad: no hold or slide menus there. Post stays the screen's
    /// floating button, as on the iPhone.
    ///
    /// The iPhone Duo's rail (`railOnRight`) is its dock moved to the side,
    /// so it keeps the dock's hold-and-slide menus on the picture, Feed and
    /// Vault (Logen, 2026-11-11), opening to the left of the rail.
    private var sidebar: some View {
        RailPinsColumn(nostrService: nostrService) { id in
            AnyView(railSectionItem(id))
        } top: {
            if railOnRight {
                AccountTabHoldItem(configService: configService, nostrService: nostrService,
                                   primary: {}, onRail: true) {
                    RailAccountPicture(configService: configService, nostrService: nostrService)
                }
            } else {
                RailAccountButton(configService: configService, nostrService: nostrService,
                                  railOnRight: dockRailOnRight)
            }
        }
        // Below the window's close/minimise/resize buttons when the app runs
        // windowed: they sit in the top-left corner, over the first item.
        .padding(.top, 20 + windowControlsInset)
        .background(WindowControlsInsetReader(inset: $windowControlsInset))
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity)
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .overlay(alignment: railOnRight ? .leading : .trailing) {
            Rectangle()
                .fill(Color.ink.opacity(0.08))
                .frame(width: 1)
                .ignoresSafeArea()
        }
    }

    /// A section on the rail: the dock's tab, as a plain button.
    @ViewBuilder
    private func railSectionItem(_ id: String) -> some View {
        switch id {
        case "feed" where railOnRight:
            FeedTabHoldItem(selected: selectedTab == 0, feedService: feedService, onTap: feedTabTapped, beside: true)
        case "feed":
            Button(action: feedTabTapped) {
                tabItemLabel(index: 0, title: "Feed", icon: RailSection.symbol("feed"))
            }
            .buttonStyle(.plain)
        case "messages" where railOnRight:
            messagesHoldItem(beside: true)
        case "messages":
            tabItem(index: 1, title: "Messages", icon: RailSection.symbol("messages"),
                    hasRedBadge: messagesUnread, isLive: groupLive.any) { messagesReselected() }
                .messagesAnchor(.bottom)
        case "profile":
            // The account picture is on top of the rail; Profile is an icon here.
            tabItem(index: 2, title: "Profile", icon: RailSection.symbol("profile")) { profileReselected() }
        case "wot" where railOnRight:
            wotHoldItem(beside: true)
        case "wot":
            tabItem(index: 3, title: "WoT", assetIcon: "WoTTab") {
                NotificationCenter.default.post(name: .wotTabReselected, object: nil)
            }
        case "relays":
            relaysItem
        case "vault" where railOnRight:
            VaultTabHoldItem(
                selected: selectedTab == 4,
                zapsOnly: configService.config.zapsOnlyMode,
                relayManager: relayManager,
                onTap: vaultTabTapped,
                beside: true
            ) {
                tabItemLabel(index: 4, title: "Vault", icon: VaultDashboard.symbol, hasRedBadge: vaultHasNews)
            }
            .vaultAnchor(.bottom)
        case "vault":
            Button(action: vaultTabTapped) {
                tabItemLabel(index: 4, title: "Vault", icon: VaultDashboard.symbol, hasRedBadge: vaultHasNews)
            }
            .buttonStyle(.plain)
            .vaultAnchor(.bottom)
        default:
            EmptyView()
        }
    }

    /// Quick taps on Feed or Vault, for the triple-tap (TabTripleTap).
    @State private var tapRun = TabTapCounter()

    private func feedTabTapped() {
        if tapRun.register(tab: 0) == 3 {
            TabTripleTap.feed(feedService)
            selectedTab = 0
            return
        }
        if selectedTab == 0 {
            NotificationCenter.default.post(name: NSNotification.Name("FeedTabReselected"), object: nil)
        } else {
            selectedTab = 0
        }
    }

    func messagesReselected() {
        if !messagesPath.isEmpty {
            messagesPath = NavigationPath()
        } else {
            NotificationCenter.default.post(name: NSNotification.Name("MessagesScrollToTop"), object: nil)
        }
    }

    private func profileReselected() {
        if !profilePath.isEmpty {
            profilePath = NavigationPath()
        } else {
            NotificationCenter.default.post(name: .havenProfileScrollToTop, object: nil)
        }
    }

    /// How far the window controls reach below the top safe area.
    @State private var windowControlsInset: CGFloat = 0

    /// Width of the iPad landscape rail.
    static let railWidth: CGFloat = 68

    private var dock: some View {
        // The per-frame fold lives in `BottomTabBarFold`, so a scroll frame
        // re-renders only the capsule, not every tab, badge and account menu
        // built here.
        BottomTabBarFold {
            expandedContent
        } collapsed: {
            collapsedContent
        }
        .onChange(of: selectedTab) { _, _ in
            // A new tab starts with the bar fully open.
            chrome.reset()
        }
    }

    // MARK: - Expanded Content

    @ViewBuilder
    private var expandedContent: some View {
        ForEach(dockLayout.layout.shown) { dockItem($0) }
    }

    @ViewBuilder
    private func dockItem(_ screen: DockScreen) -> some View {
        switch screen {
        case .feed:
            FeedTabHoldItem(selected: selectedTab == 0, feedService: feedService, onTap: feedTabTapped)
        case .messages:
            messagesHoldItem()
        case .profile:
            expandedProfileTabItem
        case .wot:
            wotHoldItem()
        case .relays:
            relaysItem
        case .vault:
            VaultTabHoldItem(
                selected: selectedTab == 4,
                zapsOnly: configService.config.zapsOnlyMode,
                relayManager: relayManager,
                onTap: vaultTabTapped
            ) {
                tabItemLabel(index: 4, title: "Vault", icon: VaultDashboard.symbol, hasRedBadge: vaultHasNews)
            }
            // What the return pill's arrow points at.
            .vaultAnchor(.bottom)
        }
    }

    /// Relays, in the dock or on a rail: a plain tab with no hold menu.
    private var relaysItem: some View {
        tabItem(index: DockScreen.relays.tab, title: "Relays", icon: RailSection.symbol("relays")) {}
    }

    private func vaultTabTapped() {
        if tapRun.register(tab: 4) == 3 {
            TabTripleTap.vault()
            selectedTab = 4
            return
        }
        if selectedTab == 4 {
            if VaultSection.shared.showsMedia {
                if !mediaPath.isEmpty {
                    mediaPath = NavigationPath()
                } else {
                    NotificationCenter.default.post(name: NSNotification.Name("MediaScrollToTop"), object: nil)
                }
            } else if !relayPath.isEmpty {
                relayPath = NavigationPath()
            } else {
                NotificationCenter.default.post(name: NSNotification.Name("RelayScrollToTop"), object: nil)
            }
        } else {
            // The dot goes to where the news is, not to the list you left.
            // A page picked from the hold menu is set first and wins.
            if relayManager.hasNewRelayActivity && VaultSection.shared.pendingMode == nil {
                VaultSection.shared.opensNewActivity = true
            }
            selectedTab = 4
        }
    }

    /// The Vault tab's dot: something came in. Unread messages dot the
    /// Messages tab instead (Logen 2026-12-02).
    private var vaultHasNews: Bool { relayManager.hasNewRelayActivity }
    /// The Messages dot: DM unread or any group unread (`MessagesDot`).
    var messagesUnread: Bool { MessagesDot.isShown(dmUnread: dmUnread.count, groupUnread: groupUnread.any) }
    /// The folded avatar's dot: Vault news or messages.
    private var foldedHasNews: Bool { MessagesDot.foldedAvatarShown(vaultNews: vaultHasNews, messagesUnread: messagesUnread) }


    // MARK: - Collapsed Content

    /// Feed, Messages and Profile compose; the Vault tab opens its dashboard
    /// and the WoT tab its My Web panel.
    private var opensVaultDashboard: Bool { selectedTab == 4 }
    private var opensMyWeb: Bool { selectedTab == 3 }
    /// Relays has no floating button, so the folded bar has none for it.
    var showsRelays: Bool { selectedTab == DockScreen.relays.tab }

    private var collapsedFABIcon: String {
        opensVaultDashboard ? VaultDashboard.symbol : opensMyWeb ? TrustMap.Layer.everyone.symbolName : "square.and.pencil"
    }

    private var showsCollapsedFAB: Bool {
        !showsRelays && (opensVaultDashboard || opensMyWeb || configService.activeAccountCanSign)
    }

    private var collapsedFABColor: Color {
        opensVaultDashboard ? VaultDashboard.buttonColor : Color.havenPurple
    }

    private var collapsedFABLabel: String {
        opensVaultDashboard ? VaultDashboard.title : opensMyWeb ? "My Web" : "Compose new post"
    }

    @ViewBuilder
    private var collapsedContent: some View {
        HStack(spacing: 16) {
            // In a group voice room: the microphone, so the room stays live
            // in the background and mutes from the folded bar.
            CollapsedVoiceRoomButton().environmentObject(nostrService)

            // Music or a minimized live stream: play/pause, left of the avatar.
            CollapsedNowPlayingButton()

            // Profile avatar — tap to expand tab bar, hold for accounts and settings
            accountSwitchButton {
                chrome.reset()
            } label: {
                AvatarView(url: activeAvatar.url, pubkey: activeHex, size: 36)
                    .overlay(
                        Circle()
                            .stroke(Color.havenPurple.opacity(0.6), lineWidth: 2)
                    )
                    .zapFlightOrigin()
                    .overlay(alignment: .topTrailing) {
                        NewsDot(isShown: foldedHasNews, size: 11)
                            .offset(x: 3, y: -3)
                    }
            }
            .accessibilityValue(foldedHasNews ? "New activity" : "")

            // Contextual FAB icon — triggers compose or relay dashboard.
            // A read-only sign-in can't sign a post: no compose button.
            if showsCollapsedFAB {
                Button {
                    if opensVaultDashboard {
                        NotificationCenter.default.post(name: .openRelayDashboard, object: selectedTab)
                    } else {
                        NotificationCenter.default.post(name: .composeFromTabBar, object: selectedTab)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(collapsedFABColor.opacity(0.15))
                            .frame(width: 36, height: 36)
                        Image(systemName: collapsedFABIcon)
                            .font(.appSystem(size: 15, weight: .bold))
                            .foregroundStyle(collapsedFABColor)
                            .symbolRenderingMode(.monochrome)
                    }
                }
                .buttonStyle(.plain)
                .tint(collapsedFABColor)
                .accessibilityLabel(collapsedFABLabel)
            }
        }
    }

    // MARK: - Tab Item

    /// `icon` is an SF Symbol; `assetIcon`, when set, is a template image from
    /// the asset catalog sized to match the symbols instead.
    private func tabItem(index: Int, title: String, icon: String = "", assetIcon: String? = nil, hasRedBadge: Bool = false, isLive: Bool = false, onReselect: @escaping () -> Void, onSelect: @escaping () -> Void = {}) -> some View {
        let selected = selectedTab == index
        return Button {
            if selectedTab == index {
                onReselect()
            } else {
                onSelect()
                selectedTab = index
            }
        } label: {
            tabItemLabel(index: index, title: title, icon: icon, assetIcon: assetIcon, hasRedBadge: hasRedBadge, isLive: isLive)
        }
        .buttonStyle(.plain)
        .accessibilityValue(GroupLive.tabValue(unread: hasRedBadge, live: isLive))
    }

    func tabItemLabel(index: Int, title: String, icon: String = "", assetIcon: String? = nil, hasRedBadge: Bool = false, isLive: Bool = false) -> some View {
        let selected = selectedTab == index
        return VStack(spacing: 4) {
            Group {
                if let assetIcon {
                    // 26pt draws the globe's 20pt circle at about 21.5pt, as tall
                    // as the Vault symbol; a circle reads smaller than a box of
                    // the same size. It scales with Text Size like the symbols.
                    let side = 26 * CGFloat(configService.config.textSizeScale)
                    Image(assetIcon)
                        .resizable()
                        .frame(width: side, height: side)
                } else {
                    Image(systemName: icon)
                        .font(.appSystem(size: 20, weight: selected ? .semibold : .regular))
                }
            }
            .foregroundStyle(selected ? Color.accentText : Color.ink)
            .frame(height: 24)
            .overlay(alignment: .topTrailing) {
                NewsDot(isShown: hasRedBadge)
                    .offset(x: 6, y: -4)
            }
            .overlay(alignment: .topLeading) {
                LiveTabBadge(isShown: isLive)
                    .offset(x: -12, y: -5)
            }
            .animation(ShellMotion.open, value: isLive)
            Text(title)
                .font(.appSystem(size: 10, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentText : Color.ink)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: - Expanded Profile Tab Item

    private var expandedProfileTabItem: some View {
        let selected = selectedTab == 2
        return accountSwitchButton {
            if selectedTab == 2 {
                if !profilePath.isEmpty {
                    profilePath = NavigationPath()
                } else {
                    NotificationCenter.default.post(name: .havenProfileScrollToTop, object: nil)
                }
            } else {
                selectedTab = 2
            }
        } label: {
            VStack(spacing: 4) {
                AvatarView(url: activeAvatar.url, pubkey: activeHex, size: 24)
                    .overlay(
                        Circle()
                            .stroke(selected ? Color.havenPurple : Color.ink.opacity(0.5), lineWidth: selected ? 2 : 1)
                    )
                    .zapFlightOrigin()
                    .frame(height: 24)
                Text("Profile")
                    .font(.appSystem(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentText : Color.ink)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
    }

    // MARK: - Account Switch Menu

    /// The avatar in the bar: a tap runs `primary`; a short hold or a slight
    /// slide opens the accounts in the dock hold menu (`AccountTabHoldItem`),
    /// the same look and timing as Feed and Vault. The menu ends with App
    /// settings and Mesh settings, so it opens with one account too.
    private func accountSwitchButton<Content: View>(
        primary: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Content
    ) -> some View {
        AccountTabHoldItem(configService: configService, nostrService: nostrService,
                           primary: primary, label: label)
    }
}

// MARK: - Fold

/// The tab bar's capsule and its scroll-linked fold. Its own view so that
/// reading `ChromeCollapse.progress`, which changes every frame of a drag,
/// re-renders only this wrapper (the same reason as `ChromeFold`): the tab
/// items and account menu are built once by `BottomTabBar` and passed in.
private struct BottomTabBarFold<Expanded: View, Collapsed: View>: View {
    @ViewBuilder var expanded: Expanded
    @ViewBuilder var collapsed: Collapsed

    @State private var availableWidth: CGFloat = 0
    @State private var collapsedSize: CGSize = .zero
    @State private var expandedHeight: CGFloat = 0

    var body: some View {
        // Both layouts are always present and cross-fade with the scroll, so
        // the bar can sit anywhere between them while the finger is down.
        // The capsule's width and height are interpolated between the two
        // measured sizes; the outer frame keeps the expanded height so the
        // safe-area inset (and every tab's content under it) never relayouts
        // per frame.
        let p = ChromeCollapse.shared.progress
        let fullWidth = max(availableWidth - 32, collapsedSize.width)
        let width = availableWidth > 0 ? lerp(fullWidth, collapsedSize.width, p) : nil
        let height = expandedHeight > 0 ? lerp(expandedHeight, collapsedSize.height, p) : nil

        ZStack {
            HStack(spacing: 0) { expanded }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
                .frame(width: availableWidth > 0 ? fullWidth : nil)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { expandedHeight = $0 }
                // Shrinks with the capsule rather than being clipped by it,
                // so every tab stays whole while it fades. Gone by 60%, and
                // the folded layout only starts at 40%, so the two never
                // read as overlapping.
                .scaleEffect(width.map { $0 / fullWidth } ?? 1)
                .opacity(ChromeCollapse.fadeOut(p))
                .allowsHitTesting(p < 0.5)
                .accessibilityHidden(p >= 0.5)

            collapsed
                .padding(6)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { collapsedSize = $0 }
                .opacity(ChromeCollapse.fadeIn(p))
                .scaleEffect(lerp(0.85, 1, p))
                .allowsHitTesting(p >= 0.5)
                .accessibilityHidden(p < 0.5)
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .applyGlassCapsule()
        .frame(maxWidth: .infinity, minHeight: expandedHeight > 0 ? expandedHeight : nil, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}

/// Reports how far below the top safe area content must start to clear the
/// window controls (iPadOS 26 windowed apps); 0 when there are none.
private struct WindowControlsInsetReader: UIViewRepresentable {
    @Binding var inset: CGFloat

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onChange = { value in
            DispatchQueue.main.async { if inset != value { inset = value } }
        }
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {}

    final class Probe: UIView {
        var onChange: ((CGFloat) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard #available(iOS 26.0, *) else { return }
            let adapted = edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
            onChange?(max(0, (adapted - safeAreaInsets.top).rounded()))
        }
    }
}
