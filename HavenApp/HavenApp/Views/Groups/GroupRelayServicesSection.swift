import SwiftUI

/// What a relay runs, on its page: services, special feeds, and what works
/// behind the scenes. Only what answered yes (`RelayServiceRules`); a relay
/// with nothing has no section, and nothing is ever called off.
struct GroupRelayServicesSection: View {
    let relayURL: String
    /// nil while it is being found out.
    let answer: RelayPageAnswer?
    /// Someone on air now, for Watch.
    let live: LiveStream?
    let onGroups: () -> Void
    let onLeave: () -> Void
    @ObservedObject private var store = RelayPageStore.shared
    @State private var watching: LiveStream?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let answer {
                section("Services", answer.services.filter { !$0.isBehindTheScenes }) { service($0) }
                section("Special feeds", answer.feeds) { feed($0) }
                section("Behind the scenes", answer.services.filter(\.isBehindTheScenes)) { service($0) }
            }
        }
        .sheet(item: $watching) { stream in
            LiveStreamPlayerView(stream: stream)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }

    @ViewBuilder
    private func section<Item: Hashable, Row: View>(_ title: LocalizedStringKey, _ items: [Item],
                                                    @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if !items.isEmpty {
            GroupPageSection(title: title) {
                VStack(spacing: 0) {
                    ForEach(items, id: \.self) { item in
                        if item != items.first { GroupPageDivider() }
                        row(item)
                    }
                }
                .groupPageCard()
            }
        }
    }

    @ViewBuilder
    private func service(_ service: RelayService) -> some View {
        switch service {
        case .streaming:
            GroupRelayServiceRow(symbol: service.symbol, title: service.title, detail: service.detail, who: service.who,
                                 button: live == nil ? nil : "Watch") { watching = live }
        case .voice:
            GroupRelayServiceRow(symbol: service.symbol, title: service.title, detail: service.detail, who: service.who,
                                 button: "See groups", action: onGroups)
        default:
            let page = service.browsePath.flatMap { path in
                RelayServiceRules.httpBase(relayURL).flatMap { URL(string: $0 + path) }
            }
            GroupRelayServiceRow(symbol: service.symbol, title: service.title, detail: service.detail, who: service.who,
                                 button: page == nil ? nil : "Browse") {
                if let page { _ = InAppBrowser.route(page) }
            }
        }
    }

    private func feed(_ feed: RelayFeed) -> some View {
        GroupRelayServiceRow(symbol: feed.kind.symbol, title: CleanMode.shown(feed.title), detail: feed.kind.detail,
                             who: feed.readers.map { $0 == .anyone ? "Anyone can read" : "Members only" },
                             button: feed.readers == .anyone ? "Open" : nil) {
            // A relay you're on has a feed of its own; any other opens in the Relays feed.
            if GroupService.shared.entries.contains(where: { $0.ref.relayURL == relayURL }) {
                GroupsFeedVisit.open(relay: relayURL, feed: feed)
                onLeave()
            } else if RelayFeedVisit.shared.open(feed.address(on: relayURL), title: "\(feed.title) · \(store.name(relayURL))") {
                onLeave()
            }
        }
    }
}

private struct GroupRelayServiceRow: View {
    let symbol: String
    let title: String
    let detail: String
    let who: String?
    let button: String?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                GroupPageMark(systemImage: symbol)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.appSystem(size: 15, weight: .semibold))
                    Text(detail)
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                    if let who {
                        HStack(spacing: 5) {
                            Image(systemName: "person.fill").font(.appSystem(size: 9)).accessibilityHidden(true)
                            Text(who)
                        }
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let button {
                Button(action: action) {
                    Text(button)
                        .font(.appSystem(size: 14, weight: .semibold))
                        .foregroundColor(.accentText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(Capsule().fill(Color.havenPurple.opacity(0.14)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("\(button), \(title)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
