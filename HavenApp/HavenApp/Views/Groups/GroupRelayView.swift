import SwiftUI

/// A group relay's page: banner, picture, name, address and about, who is
/// streaming, your groups there and the others it lists, then the services
/// and special feeds it runs. Opened from the Relay row on a group's page
/// and from "Your group relays" under the Groups list. Everything that is
/// asked of the relay is asked only while this is open (`RelayPageReader`),
/// without signing in.
/// Android twin: ui/screens/groups/GroupRelayScreen.kt (to come).
struct GroupRelayView: View {
    let relayURL: String
    /// False when it is pushed, which has its own way back.
    var showsDone = true
    /// Closes the whole sheet: a chat or a feed opens behind it.
    let onLeave: () -> Void
    @StateObject private var reader: RelayPageReader
    @ObservedObject private var store = RelayPageStore.shared
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var nameIsUnderBar = false
    @State private var stage = MotionStage()

    enum Part: Hashable { case groups, services }

    init(relayURL: String, showsDone: Bool = true, onLeave: @escaping () -> Void) {
        self.relayURL = relayURL
        self.showsDone = showsDone
        self.onLeave = onLeave
        _reader = StateObject(wrappedValue: RelayPageReader(relayURL: relayURL))
    }

    private var mine: [GroupRef] { groups.entries.map(\.ref).filter { $0.relayURL == relayURL } }

    var body: some View {
        let mine = mine
        let others = reader.groups.filter { !mine.contains($0.ref) }
        ScrollViewReader { proxy in
            let jump: (Part) -> Void = { part in stage.jump { proxy.scrollTo(part, anchor: .top) } }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    GroupRelayHeader(relayURL: relayURL, groupCount: mine.count + others.count,
                                     serviceCount: reader.answer?.count ?? 0, nameIsUnderBar: $nameIsUnderBar, onJump: jump)
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(reader.live) { GroupRelayLiveCard(stream: $0) }
                        GroupRelayGroupsSection(mine: mine, others: others, listed: reader.listed,
                                                unreachable: reader.unreachable, onLeave: onLeave)
                            .id(Part.groups)
                        GroupRelayServicesSection(relayURL: relayURL, answer: reader.answer, live: reader.live.first,
                                                  onGroups: { jump(.groups) }, onLeave: onLeave)
                            .id(Part.services)
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 32)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        #if os(iOS)
        // The banner runs up under the bar.
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(nameIsUnderBar ? .automatic : .hidden, for: .navigationBar)
        #endif
        .navigationTitle(nameIsUnderBar ? CleanMode.shown(store.name(relayURL)) : "")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                ShareLink(item: relayURL) { Image(systemName: "square.and.arrow.up") }
                    .help("Share relay")
                    .accessibilityLabel("Share relay")
            }
            if showsDone {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { reader.start() }
        .onDisappear { reader.stop() }
    }
}
