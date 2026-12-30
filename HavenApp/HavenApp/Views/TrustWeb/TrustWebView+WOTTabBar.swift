import SwiftUI

extension TrustWebView {
    // MARK: - WOT tab bar

    @ToolbarContentBuilder var toolbarItems: some ToolbarContent {
        #if os(iOS)
        if isWOTTab {
            ToolbarItem(placement: .navigationBarLeading) {
                ChromeMorphCapsule(alignment: .leading, isEnabled: false) {
                    layerMenu.tutorialAnchor(TutorialContent.wotLayers)
                }
            }
            .hidingSharedToolbarBackground()
            ToolbarItem(placement: .navigationBarTrailing) {
                ChromeMorphCapsule(alignment: .trailing, isEnabled: false) {
                    // Narrower buttons before the bar would fold the whole
                    // pill into "•••" (an iPhone 17 Pro did, at 36 pt).
                    ViewThatFits(in: .horizontal) {
                        trailingPill(buttonWidth: 36, spacing: 4)
                        trailingPill(buttonWidth: 30, spacing: 0)
                        trailingPill(buttonWidth: 26, spacing: 0)
                    }
                    .padding(.horizontal, 3)
                    .padding(.vertical, 4)
                }
            }
            .hidingSharedToolbarBackground()
        }
        #else
        if isWOTTab {
            // Global search lives here (the Search tab is gone).
            ToolbarItem(placement: .primaryAction) {
                Button { toggleSearch() } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                    .help("Search")
                    .accessibilityLabel(Text("Search"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(refreshStep != nil)
                    .accessibilityLabel(Text("Update your Web of Trust"))
            }
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 2) { ForEach(TrustMap.Filter.allCases, id: \.self) { filterButton($0) } }
            }
            // The Mac has no My Web page: the antenna is a menu of its three switches.
            ToolbarItem(placement: .primaryAction) { LiveStarsMenu() }
            ToolbarItem(placement: .primaryAction) { WebSideFlip(from: .trust) }
        }
        #endif
    }

    #if os(iOS)
    /// Search, then one ⋯ menu holding the two filters and Live stars
    /// (Logen 2026-12-19: fewer icons on the bar), then the flip to your relays.
    private func trailingPill(buttonWidth: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            IconFilterButton(icon: "magnifyingglass", tooltip: "Search",
                             isSelected: searchOpen, color: .havenPurple) { toggleSearch() }
                .tutorialAnchor(TutorialContent.wotSearch)
            WotBarMoreMenu(filters: filters, toggle: toggle, width: buttonWidth)
            WebSideFlip(from: .trust, width: buttonWidth)
        }
        .environment(\.filterButtonWidth, buttonWidth)
    }
    #endif

    var layerCounts: [TrustMap.Layer: Int] {
        countsWithHops(TrustMap.layerCounts(me: me, follows: myFollows, web: web, vouches: vouches))
    }

    /// The feed picker's shape: the layer's icon, its name and a chevron, with
    /// the rare Rebuild at the bottom after a divider. Greyed hops sit
    /// after the picker as buttons that say what unlocks them.
    private var layerMenu: some View {
        let counts = layerCounts
        let items = TrustMap.layers(hasVouches: vouches != nil, outer: outerWatch.outer)
        return Menu {
            Picker(selection: Binding(get: { layer }, set: { pickLayer($0) })) {
                ForEach(items.filter { !isLocked($0) }, id: \.self) { item in
                    layerRow(item, count: counts[item])
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)

            ForEach(items.filter { isLocked($0) }, id: \.self) { item in
                lockedLayerRow(item)
            }

            Divider()

            Button { refresh() } label: {
                Label(refreshStep == nil ? "Rebuild your web" : "Rebuilding…", systemImage: "arrow.clockwise")
            }
            .disabled(refreshStep != nil)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: layer.symbolName)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 30, height: 30)
                HStack(spacing: 3) {
                    Text(layer.title)
                        .font(.appSystem(size: 17, weight: .bold))
                    Image(systemName: "chevron.down")
                        .font(.appSystem(size: 9, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.leading, 8)
                .padding(.trailing, 12)
            }
            .padding(.leading, 7)
            .padding(.vertical, 7)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Showing: \(layer.title)")
        .accessibilityValue(counts[layer].map { "\($0.formatted()) people" } ?? "")
        .accessibilityHint("Pick which part of your web to light up, or rebuild it")
    }

    /// One open layer in the picker. Compact counts (15K) keep each row on
    /// one line; a menu row drops a second Text, so there's no subtitle.
    private func layerRow(_ item: TrustMap.Layer, count: Int?) -> some View {
        let suffix: String = count.map { " · " + $0.formatted(.number.notation(.compactName)) } ?? ""
        return Label(item.title + suffix, systemImage: item.symbolName)
            .tag(item)
    }

    /// A locked hop. A menu row keeps its title white whatever the style, so
    /// the grey is in the lock and the subtitle; a disabled row would be
    /// greyer but could not say what unlocks it.
    private func lockedLayerRow(_ item: TrustMap.Layer) -> some View {
        Button { pickLayer(item) } label: {
            Text(item.title)
            Text("Needs a desktop Vault")
            lockedIcon
        }
        .accessibilityHint(Text(TrustMapOuter.lockedLine))
    }

    /// A grey lock: menus tint SF Symbols with the accent unless the image
    /// keeps its own colour.
    private var lockedIcon: Image {
        #if canImport(UIKit)
        let lock = UIImage(systemName: "lock.fill")?.withTintColor(.systemGray, renderingMode: .alwaysOriginal)
        return lock.map(Image.init(uiImage:)) ?? Image(systemName: "lock.fill")
        #else
        return Image(systemName: "lock.fill")
        #endif
    }

    /// As the Vault's magnifying glass: opens the search, and pressed again
    /// (or ⌘F) puts the cursor back in the bar. The bar's ✕ is the one way
    /// to close, so its fold back into the icon always plays.
    func toggleSearch() {
        if searchOpen {
            NotificationCenter.default.post(name: .havenFocusSearch, object: nil)
        } else {
            openSearch()
        }
    }

    /// Under the bar: the search when it's open, the way back once you've
    /// moved off yourself, and the live pill.
    func wotTopRows(height: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 8) {
            if crumbs.count > 1 { crumbRow }
            livePill
        }
        .padding(.top, 8)
        .filterNoteHost(filterNote)
        .transition(.opacity)
    }

    /// The feed's purple "New Posts" pill, for a rebuild: its steps while it
    /// runs and how it ended. Nothing when no rebuild is running.
    @ViewBuilder private var livePill: some View {
        if refreshStep != nil || mappingWeb || liveRebuild {
            HStack(spacing: 8) {
                if refreshStep != nil, refreshValue >= 3 {
                    // How the Rebuild button's run ended.
                    Image(systemName: refreshFailed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.appSystem(size: 13, weight: .bold))
                    Text(refreshCaption)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                } else if refreshStep != nil {
                    // The Rebuild button's steps.
                    ProgressView().controlSize(.mini).tint(Color.onAccent)
                    Text(refreshCaption)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                } else {
                    ProgressView().controlSize(.mini).tint(Color.onAccent)
                    Text("Mapping your web")
                }
            }
            .font(.appSystem(size: 13, weight: .bold))
            .padding(.vertical, 10)
            .padding(.horizontal, 20)
            .frame(maxWidth: 340)
            .background(
                Capsule()
                    .fill(Color.havenPurple)
                    .shadow(color: Color.black.opacity(0.4), radius: 8, x: 0, y: 4)
            )
            .foregroundColor(.onAccent)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(refreshStep != nil ? refreshCaption : "Your web is updating")
            .transition(Motion.travel(.opacity.combined(with: .move(edge: .top))))
        }
    }

    /// Follows the relay's rebuilds while the WOT tab is open, whoever started
    /// them (the daily timer, the boot check or the dropdown): newcomers fade
    /// in as stars, and the saved web loads when the rebuild ends.
    func followRebuilds() async {
        var cursor = 0
        while !Task.isCancelled {
            let progress = await Task.detached { WotRefresh.progress() }.value
            if let progress, progress.running {
                if !liveRebuild {
                    liveRebuild = true
                    cursor = 0
                    arrivals = []
                }
                let from = cursor
                if let batch = await Task.detached(operation: { WotRefresh.newcomers(from: from) }).value {
                    cursor = batch.total
                    if !batch.pubkeys.isEmpty {
                        arrivals.formUnion(batch.pubkeys)
                        recomputeHaze()
                    }
                }
            } else if liveRebuild {
                liveRebuild = false
                cursor = 0
                // Saved: the new map has everyone that lit up. Stopped: the
                // old one stays, and the stars that came in fade back out.
                arrivals = []
                await FeedService.shared.loadWotPubkeysInBackground()
                recomputeHaze()
            }
            // Every few seconds, rebuilding or not: newcomers arrive in
            // batches, and each check that finds some wakes the globe.
            try? await Task.sleep(for: .seconds(5))
        }
    }
}

#if os(iOS)
/// The WOT bar's ⋯ menu: the filters and Live stars as ticked rows. The ⋯
/// turns purple while a filter is on. Live rings are always on (Logen, 12-19).
struct WotBarMoreMenu: View {
    let filters: Set<TrustMap.Filter>
    let toggle: (TrustMap.Filter) -> Void
    let width: CGFloat
    @AppStorage(LiveArcsSetting.key) private var stars = LiveArcsSetting.defaultOn

    var body: some View {
        Menu {
            Section("Show only") {
                ForEach(TrustMap.Filter.allCases, id: \.self) { filter in
                    Toggle(isOn: Binding(get: { filters.contains(filter) }, set: { _ in toggle(filter) })) {
                        Label(filter.title, systemImage: filter.symbolName)
                    }
                }
            }
            Section("Live") {
                Toggle(isOn: $stars) { Label("Live stars", systemImage: "antenna.radiowaves.left.and.right") }
                // Plain line: what the always-on live rings contact (Logen, 12-19).
                Text("Live rings check HiveTalk and live relays")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.appSystem(size: 17, weight: .semibold))
                .foregroundColor(filters.isEmpty ? .secondary : .havenPurple)
                .frame(width: width, height: IconFilterButton.minHeight)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("More"))
    }
}
#endif
