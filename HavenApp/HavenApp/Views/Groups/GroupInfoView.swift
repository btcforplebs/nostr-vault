import SwiftUI

/// A group's page: banner, picture, name and about, Join or Open chat, who
/// is in voice, then recent activity, photos and videos, links and people.
/// For any group, joined or not: a private one you're not in shows only its
/// public details, and the chat of one you haven't joined is read only while
/// this is open (`GroupService.followPageChat`). Always a sheet, so the chat
/// under it keeps its words and photos. Everything you can change is behind
/// ⋯ (`GroupManageView`). Android twin: ui/screens/groups/GroupInfoScreen.kt.
struct GroupInfoView: View {
    let link: GroupLink
    /// False when it is pushed into another sheet, which has its own way back.
    var showsDone = true
    /// Open chat, and a join that let you in.
    let onOpenChat: () -> Void
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared
    /// Types learnt for bare Blossom links (ChatMediaTypeProbe).
    @ObservedObject private var probe = ChatMediaTypeProbe.shared
    @EnvironmentObject var nostrService: NostrService
    @Environment(\.dismiss) private var dismiss
    @State private var reader = GroupPageReader()
    /// Messages opened with Reveal, for as long as the page is open.
    @State private var revealed: Set<String> = []
    @State private var joining = false
    @State private var showingVoiceRoom = false
    @State private var showingProfile: IdentifiableString?
    @State private var showingMedia: IdentifiableURL?
    /// The name has scrolled under the bar, so the bar says it.
    @State private var nameIsUnderBar = false
    /// Moves the sections when Reveal makes one taller.
    @State private var stage = MotionStage()
    @Namespace private var mediaZoom

    private var ref: GroupRef { link.ref }
    private var state: GroupService.GroupState? { groups.states[ref] }
    private var isMember: Bool { groups.isMember(ref) }
    private var isLocked: Bool { GroupPage.isLocked(isMember: isMember, isPrivate: state?.info?.isPrivate == true) }
    /// Its details are in, or it is yours: the sections may show.
    private var isKnown: Bool { isMember || state?.info != nil }

    var body: some View {
        let shown = reader.read(state?.timeline.messages ?? [], probed: probe.types, revealed: revealed,
                                gate: feed.feedGate, me: groups.account)
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 16) {
                    GroupPageHeader(ref: ref, isMember: isMember, isLocked: isLocked, nameIsUnderBar: $nameIsUnderBar)
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.appSystem(size: 14))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 16)
                    }
                    GroupPageActions(link: link, isMember: isMember, working: $joining, onOpenChat: onOpenChat)
                        .padding(.horizontal, 16)
                }
                Group {
                    if isLocked {
                        GroupPageLockedCard()
                    } else if isKnown {
                        GroupPageVoiceCard(ref: ref, isMember: isMember, showingRoom: $showingVoiceRoom,
                                           onProfile: openProfile)
                        GroupPageActivitySection(ref: ref, page: shown, isMember: isMember, onOpenChat: onOpenChat,
                                                 onReveal: reveal)
                        GroupPageMediaSection(ref: ref, media: shown.media, onOpen: openMedia, zoom: mediaZoom)
                        GroupPageLinksSection(links: shown.links)
                        GroupPagePeopleSection(ref: ref, onProfile: openProfile)
                    }
                    GroupPageRelayCard(ref: ref)
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 32)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .disabled(joining)
        #if os(iOS)
        // The banner runs up under the bar.
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(nameIsUnderBar ? .automatic : .hidden, for: .navigationBar)
        #endif
        .navigationTitle(nameIsUnderBar ? CleanMode.shown(groups.displayName(ref)) : "")
        .toolbar { toolbar }
        .onAppear {
            groups.startPreview(ref)
            probeTypes()
        }
        .onDisappear { groups.endPreview(ref) }
        .onChange(of: state?.timeline.messages.last?.id) { _, _ in probeTypes() }
        .sheet(isPresented: $showingVoiceRoom) {
            NavigationStack { GroupVoiceRoomView(ref: ref) }
                .environmentObject(nostrService)
                #if os(macOS)
                .frame(minWidth: 380, minHeight: 460)
                #endif
        }
        .groupProfileSheet($showingProfile)
        .mediaViewer(item: $showingMedia, namespace: mediaZoom)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            if isMember {
                NavigationLink {
                    GroupManageView(ref: ref) { dismiss() }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .help("Group settings")
                .accessibilityLabel("Group settings")
            } else {
                GroupShareMenu(ref: ref)
            }
        }
        if showsDone {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    /// Why the group can't be shown. A relay that keeps its chat for members
    /// isn't a fault on the page of one you haven't joined.
    private var problem: String? {
        if !isMember, state?.problem != nil, state?.problemRole == .content { return nil }
        return groups.problem(for: ref)
    }

    private func openProfile(_ pubkey: String) { showingProfile = IdentifiableString(id: pubkey) }
    private func openMedia(_ url: URL, _ all: [URL]) { showingMedia = IdentifiableURL(url: url, allURLs: all) }

    private func reveal(_ messages: [GroupMessage]) {
        stage.move { revealed.formUnion(messages.map(\.id)) }
        probeTypes()
    }

    /// Asks what the newest bare blob links are, for messages that show (as the chat does).
    private func probeTypes() {
        let gate = feed.feedGate
        for m in (state?.timeline.messages ?? []).suffix(GroupPageReader.probed)
        where GroupPageReader.fold(m, gate: gate, me: groups.account, revealed: revealed) == .shown {
            let unknown = ChatMediaTypes.unknownBlobLinks(in: m.content, known: m.mediaTypes)
            if !unknown.isEmpty { probe.probe(unknown) }
        }
    }
}

/// "Only members can see inside": where a private group's sections would be.
private struct GroupPageLockedCard: View {
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "lock.fill")
                .font(.appSystem(size: 28))
                .foregroundColor(.accentText)
                .frame(width: 76, height: 76)
                .background(Circle().fill(Color.havenPurple.opacity(0.14)))
                .padding(.bottom, 9)
                .accessibilityHidden(true)
            Text("Only members can see inside")
                .font(.appSystem(size: 18, weight: .semibold))
            Text("The chat, voice, photos, links and people show up here once you're in.")
                .font(.appSystem(size: 14))
                .foregroundColor(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 26)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .groupPageCard()
    }
}

/// Where the group lives, and its address to copy.
private struct GroupPageRelayCard: View {
    let ref: GroupRef

    var body: some View {
        GroupPageSection(title: "Relay") {
            HStack(spacing: 12) {
                GroupPageMark(systemImage: "server.rack")
                VStack(alignment: .leading, spacing: 2) {
                    Text(ref.host)
                        .font(.appSystem(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(ref.canonicalId)
                        .font(.appSystem(size: 12).monospaced())
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .groupPageCard()
        }
    }
}
