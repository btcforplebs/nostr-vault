import SwiftUI

/// The row under the bar: only the feeds the chosen relay has, then "…"
/// with its special feeds, the Web of Trust shield and its page.
struct GroupsFeedRow<TrustItems: View>: View {
    @ViewBuilder let trustItems: () -> TrustItems
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        let page = store.page
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(page.tabs) { tab in
                            chip(tab.title, selected: page.spot == .tab(tab), dot: hasDot(tab, page)) { store.open(.tab(tab)) }
                                .accessibilityIdentifier("groupsFeed.\(tab.rawValue)")
                                .id(tab.rawValue)
                        }
                        if case .feed(let feed) = page.spot {
                            chip(CleanMode.shown(feed.title), selected: true, dot: false) {}
                                .id("feed")
                        }
                    }
                    .padding(.leading, 16)
                }
                .onChange(of: page.spot, initial: true) { _, spot in
                    if case .tab(let tab) = spot { proxy.scrollTo(tab.rawValue) } else { proxy.scrollTo("feed") }
                }
            }
            more(page)
                .padding(.trailing, 16)
        }
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private func hasDot(_ tab: GroupsFeedTab, _ page: GroupsFeedStore.Page) -> Bool {
        switch tab {
        case .live: return page.isLive
        case .voice: return page.inVoice
        case .notes, .media: return false
        }
    }

    private func chip(_ title: String, selected: Bool, dot: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                if dot { Circle().fill(selected ? Color.onAccent : Color.liveGreen).frame(width: 7, height: 7) }
            }
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(selected ? .onAccent : .secondary)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Capsule().fill(selected ? Color.havenPurple : Color.platformSecondaryGroupedBackground))
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(dot ? "Live now" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func more(_ page: GroupsFeedStore.Page) -> some View {
        Menu {
            GroupsFeedMoreItems(trustItems: trustItems)
        } label: {
            Image(systemName: "ellipsis")
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 42, height: 34)
                .background(Capsule().fill(Color.platformSecondaryGroupedBackground))
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .accessibilityLabel("More")
        .accessibilityIdentifier("groupsFeed.more")
    }
}

/// What "…" lists.
struct GroupsFeedMoreItems<TrustItems: View>: View {
    @ViewBuilder let trustItems: () -> TrustItems
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        let page = store.page
        if !page.feeds.isEmpty {
            Section {
                ForEach(page.feeds) { feed in
                    Button { store.open(.feed(feed)) } label: {
                        Label(CleanMode.shown(feed.title), systemImage: page.spot == .feed(feed) ? "checkmark" : feed.kind.symbol)
                    }
                }
            }
        }
        Section { trustItems() }
        if let relay = page.relay {
            Section {
                Button { GroupPreviewInbox.shared.open(relay: relay.url) } label: {
                    Label("About \(CleanMode.shown(relay.name))", systemImage: "info.circle")
                }
            }
        }
    }
}
