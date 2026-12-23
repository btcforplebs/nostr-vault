import SwiftUI

#if os(iOS)
extension TrustWebView {
    // MARK: - My Web

    /// The WOT tab's floating button, where the other tabs have Post. It
    /// opens My Web, the tab's dashboard, as the Vault tab's button opens
    /// the Vault Dashboard. It steps aside while a trust card or a profile
    /// is up (Logen, 10/14).
    var myWebHUD: some View {
        let shown = card == nil && !wotSheetOpen && !searchOpen
        return ZStack(alignment: .bottomTrailing) {
            if shown {
                ChromeFold(anchor: .bottomTrailing, holdsItsPlace: false) { myWebButton }
                    .transition(ShellMotion.grow(from: 0.85, anchor: .bottomTrailing))
            }
        }
        // Shares the row above the tab bar with the music mini player.
        .modifier(FloatingButtonSlot())
        .animation(Motion.panel, value: shown)
        .onReceive(NotificationCenter.default.publisher(for: .composeFromTabBar)) { note in
            // The folded tab bar's button, on this tab.
            guard (note.object as? Int) == 3 else { return }
            closeCard()
            openMyWeb()
        }
        .sheet(isPresented: $myWebOpen) {
            NavigationStack {
                myWebDashboard
                    .navigationTitle("")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { myWebOpen = false }
                        }
                        ToolbarItem(placement: .principal) {
                            Label("My Web", systemImage: TrustMap.Layer.everyone.symbolName)
                                .labelStyle(.titleAndIcon)
                                .font(.appSystem(size: 17, weight: .bold, design: .rounded))
                        }
                    }
                    .toolbarColorScheme(.dark, for: .navigationBar)
            }
            // A screen of the web of trust: Dark like the globe, in every mode.
            .presentationBackground(Color.platformWindowBackground)
            .environment(\.colorScheme, .dark)
        }
    }

    func openMyWeb() {
        if followsBackLoaded == nil { loadFollowsBack() }
        myWebOpen = true
    }

    /// Also laid out unseen beside the live button, which stops short of it.
    var myWebButton: some View {
        Button { openMyWeb() } label: {
            HStack(spacing: 6) {
                Image("WoTTab")
                    .resizable()
                    .frame(width: 18, height: 18)
                Text("My Web")
                    .font(.appSystem(size: 14, weight: .bold, design: .rounded))
            }
            .foregroundColor(.onAccent)
            .frame(height: FloatingButtonRow.buttonHeight)
            .padding(.horizontal, 18)
            .background(
                Capsule()
                    .fill(LinearGradient(colors: [Color.havenPurple, Color.havenPurpleLight],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: Color.havenPurple.opacity(0.35), radius: 8, x: 0, y: 4)
            )
        }
        .buttonStyle(PressScaleButtonStyle())
        .hoverEffect(.lift)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("My Web"))
        .accessibilityHint(Text("Opens your web's dashboard"))
    }

    private var myWebDashboard: MyWebDashboardView {
        let matches = filterMatches
        return MyWebDashboardView(
            me: me,
            counts: layerCounts,
            layers: TrustMap.layers(hasVouches: vouches != nil, outer: outerWatch.outer),
            hasVouches: vouches != nil,
            follows: myFollows.subtracting([me]).count,
            talk: matches[.talk]?.count ?? 0,
            followsBack: followsBackLoaded == true ? matches[.followsBack]?.count ?? 0 : nil,
            followsBackChecking: followsBackLoaded == nil,
            rebuiltAt: FeedService.shared.wotCacheStamp?.modified,
            rebuilding: refreshStep != nil,
            layer: layer,
            locked: TrustMap.Layer.allCases.filter { isLocked($0) },
            filters: filters,
            onLayer: { picked in
                jump(to: 0)
                pickLayer(picked)
                myWebOpen = false
            },
            onFilter: { filter in
                if !filters.contains(filter) { toggle(filter) }
                myWebOpen = false
            },
            onPerson: { picked in
                myWebOpen = false
                jump(to: 0)
                if picked != me { openCard(picked) }
            },
            onRebuild: { refresh() },
            onRingPick: { picked in
                myWebOpen = false
                tapped(picked)
            }
        )
    }
}

/// My Web: what the WOT tab's globe holds, in numbers, and who is new in it.
/// A row puts that part of your web on the globe and closes the page; a face
/// opens that person's card. Live stars has its three switches here
/// (`LiveStarsSwitches`); the bar's antenna is the first of them.
struct MyWebDashboardView: View {
    let me: String
    let counts: [TrustMap.Layer: Int]
    let layers: [TrustMap.Layer]
    let hasVouches: Bool
    let follows: Int
    let talk: Int
    /// nil while it is unknown: still being read, or the relay has none.
    let followsBack: Int?
    let followsBackChecking: Bool
    let rebuiltAt: Date?
    let rebuilding: Bool
    let layer: TrustMap.Layer
    /// Listed hops greyed out until a desktop Vault ranks them.
    let locked: [TrustMap.Layer]
    let filters: Set<TrustMap.Filter>
    let onLayer: (TrustMap.Layer) -> Void
    let onFilter: (TrustMap.Filter) -> Void
    /// A face in New in your web: close the page and show their card.
    let onPerson: (String) -> Void
    let onRebuild: () -> Void
    /// A face in an outer ring's sheet (Desktop Vault).
    let onRingPick: (String) -> Void

    @Environment(\.openURL) private var openURL
    static let plebsVsZombiesURL = URL(string: "https://plebsvszombies.cc")!
    static let newcomersDetail = "People your follows started following this week. Tap one to see how they reach you."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headline
                if follows > 0 {
                    DashboardSection(title: "New in your web") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(MyWebDashboardView.newcomersDetail)
                                .font(.appSystem(size: 12))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            WotNewcomersView(me: me, showsTitle: false, faceSize: 40, onOpen: onPerson)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
                DashboardSection(title: "Who you can see") {
                    ForEach(Array(layers.enumerated()), id: \.element) { index, item in
                        if index > 0 { DashboardDivider() }
                        let isLocked = locked.contains(item)
                        countRow(icon: isLocked ? "lock.fill" : item.symbolName, title: item.title,
                                 detail: isLocked ? TrustMapOuter.lockedLine : detail(for: item),
                                 count: isLocked || (item.hop != nil && counts[item] == nil) ? nil : counts[item] ?? 0, selected: item == layer) { onLayer(item) }
                            .opacity(isLocked ? 0.45 : 1)
                    }
                }
                DashboardSection(title: "With you") {
                    countRow(icon: TrustMap.Filter.talk.symbolName, title: TrustMap.Filter.talk.title,
                             detail: "Replies, reposts, likes and zaps, either way",
                             count: talk, selected: filters.contains(.talk)) { onFilter(.talk) }
                    DashboardDivider()
                    countRow(icon: TrustMap.Filter.followsBack.symbolName, title: TrustMap.Filter.followsBack.title,
                             detail: followsBackDetail,
                             count: followsBack, selected: filters.contains(.followsBack)) { onFilter(.followsBack) }
                }
                MyWebDesktopVaultSection(onPick: onRingPick)
                DashboardSection(title: "Live stars") { LiveStarsSwitches() }
                DashboardSection(title: "Upkeep") {
                    DashboardRow(icon: "arrow.clockwise", title: "Rebuild your web",
                                 detail: rebuiltText, state: .info) {
                        RowButton(title: "Rebuild", isLoading: rebuilding, action: onRebuild)
                            .disabled(rebuilding)
                    }
                    DashboardDivider()
                    // Cleaning up follows happens on Plebs vs. Zombies, not in this app (Logen 2026-11-01).
                    DashboardRow(icon: "arrow.up.right.square", title: "Plebs vs Zombies",
                                 detail: "Clean up your follows on plebsvszombies.cc", state: .info) {
                        RowButton(title: "Open") { openURL(Self.plebsVsZombiesURL) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
    }

    /// The one big number: everyone on your globe.
    private var headline: some View {
        let everyone = counts[.everyone] ?? 0
        return HStack(spacing: 14) {
            Image("WoTTab")
                .resizable()
                .frame(width: 34, height: 34)
                .padding(10)
                .background(Color.havenPurple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(everyone.formatted()) people")
                    .font(.appSystem(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("in your web: who you follow, and who they follow")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color.platformCardBackground, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.platformCardBorder, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func detail(for item: TrustMap.Layer) -> String {
        switch item {
        case .everyone: return "Your whole web"
        case .following: return "People you follow"
        case .close: return "Followed by \(TrustMap.closeVouches)+ people you follow"
        case .hop3, .hop4, .hop5: return "The best of the ring \(item.hop ?? 0) hops out"
        }
    }

    private var followsBackDetail: String {
        if let followsBack, follows > 0 {
            return "\(followsBack.formatted()) of the \(follows.formatted()) people you follow"
        }
        return followsBackChecking ? "Checking who follows you…" : "Your vault hasn't seen your followers yet"
    }

    private var rebuiltText: String {
        if rebuilding { return "Rebuilding now…" }
        guard let rebuiltAt else { return "Your vault rebuilds it once a day" }
        return "Last rebuilt \(rebuiltAt.formatted(.relative(presentation: .named))). Your vault rebuilds it once a day"
    }

    private func countRow(icon: String, title: String, detail: String, count: Int?, selected: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RowIcon(icon: icon, state: .info)
                RowText(title: title, detail: detail)
                Text(count.map { $0.formatted() } ?? "–")
                    .font(.appSystem(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundColor(selected ? .accentText : .primary)
                Image(systemName: selected ? "checkmark" : "chevron.right")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(selected ? .accentText : .secondary)
                    .frame(width: 14)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(count.map { "\($0.formatted()) people" } ?? "Not known yet"))
        .accessibilityHint(Text("Shows them on the globe"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
