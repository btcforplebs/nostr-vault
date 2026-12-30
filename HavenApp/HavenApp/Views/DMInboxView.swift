import SwiftUI

/// What is pushed over the inbox. One value, so a chat asked for while
/// another page is up takes its place instead of piling on top.
enum MessagesPage: Hashable {
    case person(String)
    /// A relay's chats, by its address; `openedGroup` is pushed over them.
    case relay(String)
    case requests
}

/// Messages: your group relays in a row on top (`MessagesRelaysSection`),
/// people below. A relay opens on its chats (`RelayChatsList`). On iOS it
/// sits in the tab's navigation stack; on the Mac it brings its own.
/// A chat asked for (a tapped notification, a link, the swipe-up) comes
/// through `DMInboxRoute`.
struct DMInboxView: View {
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @StateObject private var dmService = DMService.shared
    @ObservedObject private var route = DMInboxRoute.shared
    @State private var showingJoinGroup = false
    @State private var showingCreateGroup = false

    @State private var page: MessagesPage?
    /// The chat open over its relay's list; `page` is that relay.
    @State private var openedGroup: GroupRef?
    /// The chat open in the right pane of the iPad's two-pane inbox: a
    /// person, or a group's `MessagesChat.tag`.
    @State private var selectedConversation: String?
    /// The relay whose chats fill the iPad's left pane.
    @State private var paneRelay: String?
    @State private var showingCompose = false
    /// The inbox's own width: a two-pane layout needs room for both, which a
    /// regular size class alone doesn't promise (Split View, Slide Over).
    @State private var paneWidth: CGFloat = 0
    /// Messages search, over names and decrypted text on this device only.
    @State private var searchText = ""
    /// The search field shows only after the magnifying glass is tapped.
    @State private var searchShown = false
    /// Requests in the left pane instead of the inbox (iPad two-pane).
    @State private var showingRequestsInPane = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    /// False while the Vault half holding the inbox is hidden: its ⌘R then
    /// belongs to the Media page.
    @Environment(\.vaultPageShowing) private var vaultPageShowing

    /// The list and the open conversation side by side, as Messages does on
    /// iPad, instead of the conversation pushing over the list.
    private var usesTwoPane: Bool {
        #if os(iOS)
        return horizontalSizeClass == .regular && paneWidth >= DMInboxMetrics.minTwoPaneWidth
        #else
        return false
        #endif
    }

    /// Opens a conversation: selected into the right pane, or pushed.
    private func open(_ pubkey: String) {
        if usesTwoPane {
            selectedConversation = pubkey
        } else {
            openedGroup = nil
            page = .person(pubkey)
        }
    }

    /// Opens a group's chat with its relay's chats behind it.
    private func openGroup(_ ref: GroupRef) {
        if usesTwoPane {
            showingRequestsInPane = false
            paneRelay = ref.relayURL
            selectedConversation = MessagesChat.tag(ref)
        } else {
            page = .relay(ref.relayURL)
            openedGroup = ref
        }
    }

    private func openRelay(_ url: String) {
        openedGroup = nil
        if usesTwoPane {
            showingRequestsInPane = false
            paneRelay = url
        } else {
            page = .relay(url)
        }
    }

    private func openRequests() {
        if usesTwoPane {
            paneRelay = nil
            showingRequestsInPane = true
        } else {
            page = .requests
        }
    }

    /// Back to the inbox itself.
    private func showInbox() {
        openedGroup = nil
        page = nil
        paneRelay = nil
        showingRequestsInPane = false
    }

    /// The relay on screen, for the swipe-up's checkmark.
    private var relayShowing: String? {
        if usesTwoPane { return paneRelay }
        if case .relay(let url)? = page { return url }
        return nil
    }

    /// New message: pick the person and their chat opens (B2). Opened once
    /// the sheet is down, so the push lands on the inbox and not the sheet.
    private var newChatPicker: some View {
        DMNewChatPicker { pubkey in
            showingCompose = false
            DispatchQueue.main.async { open(pubkey) }
        }
        .environmentObject(nostrService)
        .environmentObject(configService)
    }

    /// Asked for by the swipe-up, a link or a notification. It lands as it is:
    /// the sheets and a typed search close, so nothing hides or filters it.
    private func show(_ pick: MessagesDockMenu.Pick) {
        showingCompose = false
        showingJoinGroup = false
        showingCreateGroup = false
        searchText = ""
        searchShown = false
        switch pick {
        case .inbox:
            showInbox()
            selectedConversation = nil
        case .relay(let url):
            openRelay(url)
        case .group(let ref):
            openGroup(ref)
        }
    }

    private var isSearching: Bool { !DMSearch.normalizedQuery(searchText).isEmpty }

    /// The tray in the top-right: Requests pushed, or swapped into the iPad's left pane.
    private var requestsButton: some View {
        DMRequestsButton(isActive: usesTwoPane && showingRequestsInPane) {
            if usesTwoPane, showingRequestsInPane { showingRequestsInPane = false } else { openRequests() }
        }
    }

    var body: some View {
        #if os(iOS)
        inbox
        #else
        NavigationStack { inbox }
        #endif
    }

    private var inbox: some View {
            dmContentView
            .messagesSearch(text: $searchText, shown: $searchShown)
            .onChange(of: searchShown) { _, shown in if !shown { searchText = "" } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
            // Rotating, or resizing in Split View, moves what is open between
            // the panes and the pushed stack instead of losing it.
            .onChange(of: usesTwoPane) { _, twoPane in moveOpen(toPanes: twoPane) }
            .navigationDestination(item: $page) { pageView($0) }
            .sheet(isPresented: $showingJoinGroup) {
                GroupJoinSheet(onJoined: { ref in DispatchQueue.main.async { openGroup(ref) } },
                               onRelay: { url in DispatchQueue.main.async { openRelay(url) } },
                               onCreate: { afterSheet { showingCreateGroup = true } })
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 360)
                #endif
            }
            .sheet(isPresented: $showingCreateGroup) {
                GroupCreateSheet { ref in DispatchQueue.main.async { openGroup(ref) } }
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 520)
                #endif
            }
            .onChange(of: relayShowing, initial: true) { _, url in MessagesRelays.shared.showing = url }
            // Switching account closes the open chat, Requests and the new
            // message sheet, so nothing of the old account's stays open (A5).
            .onChange(of: configService.activeAccountHexPubkey) { _, _ in
                showInbox()
                selectedConversation = nil
                showingCompose = false
                searchText = ""
                searchShown = false
                showingJoinGroup = false
                showingCreateGroup = false
            }
            // A conversation asked for: on arrival, or while already open.
            .onChange(of: route.request, initial: true) { _, _ in
                if let peer = route.takePeer() { open(peer) }
                if let list = route.takeList() { show(list) }
            }
            #if os(iOS)
            // Its own tab now: the title says where you are.
            .navigationTitle(String(localized: "dm.inbox.title"))
            .navigationBarTitleDisplayMode(.inline)
            .hidingMessagesBarTitle()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { MessagesTitlePill() }
                    .hidingSharedToolbarBackground()
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 16) {
                        MessagesSearchButton(shown: $searchShown)

                        requestsButton

                        Button(action: { dmService.markAllAsRead() }) {
                            Image(systemName: "checkmark.circle")
                                .font(.appSystem(size: 16, weight: .semibold))
                                .foregroundColor(.accentText)
                        }
                        .help(String(localized: "dm.inbox.markAllRead"))

                        Button(action: { showingCompose = true }) {
                            Image(systemName: "square.and.pencil")
                                .font(.appSystem(size: 16, weight: .semibold))
                                .foregroundColor(.accentText)
                        }
                    }
                }
            }
            .sheet(isPresented: $showingCompose) { newChatPicker }
            #else
            .navigationTitle(String(localized: "dm.inbox.title"))
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    HStack(spacing: 12) {
                        // macOS has no pull-to-refresh, so `.refreshable` on the
                        // conversation list was a refresh path with no pointer or
                        // keyboard way to reach it.
                        Button(action: { dmService.refresh() }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.appSystem(size: 15, weight: .semibold))
                                .foregroundColor(.accentText)
                        }
                        .help(String(localized: "dm.inbox.refresh"))
                        .keyboardShortcut(vaultPageShowing ? KeyboardShortcut("r", modifiers: .command) : nil)

                        MessagesSearchButton(shown: $searchShown, size: 15)
                            .keyboardShortcut(vaultPageShowing ? KeyboardShortcut("f", modifiers: .command) : nil)

                        DMRequestsButton(size: 15) { openRequests() }

                        Button(action: { dmService.markAllAsRead() }) {
                            Image(systemName: "checkmark.circle")
                                .font(.appSystem(size: 15, weight: .semibold))
                                .foregroundColor(.accentText)
                        }
                        .help(String(localized: "dm.inbox.markAllRead"))

                        Button(action: { showingCompose = true }) {
                            Image(systemName: "square.and.pencil")
                                .font(.appSystem(size: 15, weight: .semibold))
                                .foregroundColor(.accentText)
                        }
                        .help(String(localized: "dm.inbox.newMessage"))
                    }
                }
            }
            .sheet(isPresented: $showingCompose) {
                newChatPicker.frame(minWidth: 400, minHeight: 350)
            }
            #endif
    }

    // MARK: - Pages

    @ViewBuilder
    private func pageView(_ page: MessagesPage) -> some View {
        switch page {
        case .person(let pubkey):
            DMThreadView(counterpartyPubkey: pubkey)
                .environmentObject(nostrService)
                .environmentObject(configService)
                .id(pubkey)
        case .relay(let url):
            relayPage(url)
        case .requests:
            DMRequestsView()
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
    }

    /// A relay's chats, and the chat open over them.
    private func relayPage(_ url: String) -> some View {
        let beside = RelayChatsBar.Beside.list(in: paneWidth)
        return RelayChatsList(relay: url) { openJoined($0, from: url) }
            .id(url)
            .environmentObject(nostrService)
            .navigationTitle(CleanMode.shown(RelayPageStore.shared.name(url)))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .automatic) { RelayChatsButtons(relay: url, saysFeed: beside == .feed) }
            }
            .modifier(RelayChatsBar(relay: url, width: paneWidth, beside: beside) {
                if let ref = $0 { openedGroup = ref }
            })
            .navigationDestination(item: $openedGroup) { ref in
                GroupChatView(ref: ref) { openedGroup = $0 }
                    .environmentObject(nostrService)
                    // Another chat opened over this one starts afresh, as in the two-pane view.
                    .id(ref)
            }
    }

    /// A row was tapped, or a Join there let you in; a join can take a while,
    /// so it opens nothing once you have gone elsewhere.
    private func openJoined(_ ref: GroupRef, from url: String) {
        guard relayShowing == url, openedGroup == nil else { return }
        openGroup(ref)
    }

    /// One sheet can only follow another once that one is down.
    private func afterSheet(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: action)
    }

    private func moveOpen(toPanes twoPane: Bool) {
        if twoPane {
            switch page {
            case .person(let pubkey)?: selectedConversation = pubkey
            case .relay(let url)?:
                paneRelay = url
                if let openedGroup { selectedConversation = MessagesChat.tag(openedGroup) }
            case .requests?: showingRequestsInPane = true
            case nil: break
            }
            openedGroup = nil
            page = nil
        } else {
            let selected = selectedConversation, relay = paneRelay, requests = showingRequestsInPane
            selectedConversation = nil
            showInbox()
            if let ref = selected.flatMap(groupTagged) {
                openGroup(ref)
            } else if let selected, !selected.hasPrefix("group:") {
                open(selected)
            } else if let relay {
                openRelay(relay)
            } else if requests {
                openRequests()
            }
        }
    }

    /// The group a selection names, while it is one of yours.
    func groupTagged(_ tag: String) -> GroupRef? {
        guard tag.hasPrefix("group:") else { return nil }
        return GroupService.shared.entries.first { MessagesChat.tag($0.ref) == tag }?.ref
    }

    // MARK: - The inbox

    private var dmContentView: some View {
        dmContentList
            .safeAreaInset(edge: .top, spacing: 0) { DMInboxBanners(dmService: dmService) }
    }

    @ViewBuilder
    private var dmContentList: some View {
        // iPad two-pane searches inside its left column (twoPaneView), so a
        // picked hit opens in the right pane.
        if usesTwoPane {
            twoPaneView
        } else if isSearching {
            DMSearchResultsList(
                hits: DMSearchHits.find(searchText, inbox: dmService.visibleConversations,
                                        requests: dmService.requestConversations,
                                        profiles: nostrService.profiles),
                query: searchText)
        } else {
            inboxList
        }
    }

    private static let topID = "messages-top"

    /// Groups on top, people below: the whole screen, or the iPad's left pane.
    var inboxList: some View {
        ScrollViewReader { proxy in
            List {
                MessagesRelaysSection(onOpen: openRelay, onJoin: { showingJoinGroup = true })
                    .id(Self.topID)
                    .chatRow(background: .clear)
                Text("People")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .chatRow(background: .clear)
                if !dmService.requestConversations.isEmpty {
                    DMRequestsRow { openRequests() }
                        .padding(.horizontal, 16)
                        .chatRow(background: .clear)
                }
                people
                DMMutedWordsRow(dmService: dmService)
                    .padding(.horizontal, 16)
                    .chatRow(background: .clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.platformWindowBackground.ignoresSafeArea())
            .refreshable { dmService.refresh() }
            // Tapping the Messages tab again goes back to the inbox, then to its top.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("MessagesScrollToTop"))) { _ in
                if page != nil { return showInbox() }
                withAnimation(Motion.scrollJump) { proxy.scrollTo(Self.topID, anchor: .top) }
            }
        }
    }

    @ViewBuilder
    private var people: some View {
        let shown = dmService.visibleConversations
        if !shown.isEmpty {
            ForEach(shown) { conversation in
                Button { open(conversation.id) } label: {
                    ConversationRow(conversation: conversation, nostrService: nostrService)
                }
                .buttonStyle(ChatRowButtonStyle(selected: usesTwoPane && conversation.id == selectedConversation))
                .id(conversation.id)
                .chatRow()
            }
        } else if dmService.savedChatsWait && dmService.conversations.isEmpty {
            // Not "No Messages Yet": the line above says why it's empty.
            EmptyView()
        } else if dmService.isLoading && dmService.conversations.isEmpty {
            // Still coming in: not "No Messages Yet" on launch, a switch or
            // while the relays don't answer (B7).
            DMInboxLoadingView()
                .frame(height: 220)
                .chatRow(background: .clear)
        } else {
            DMInboxEmptyView()
                .chatRow(background: .clear)
        }
    }
}

// MARK: - Requests

/// Conversations from strangers. Answering one moves it to the inbox.
struct DMRequestsView: View {
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @StateObject private var dmService = DMService.shared
    /// Search within Requests only (web parity, #1600).
    @State private var searchText = ""

    /// Every request, or the ones matching the search with their matched words.
    private var shown: [DMSearchHit] {
        if DMSearch.normalizedQuery(searchText).isEmpty {
            return dmService.requestConversations.map { DMSearchHit(conversation: $0, isRequest: true, excerpt: nil) }
        }
        return DMSearchHits.find(searchText, inbox: [], requests: dmService.requestConversations,
                                 profiles: nostrService.profiles)
    }

    var body: some View {
        let shown = shown
        List {
            Section {
                if shown.isEmpty {
                    Text(dmService.requestConversations.isEmpty ? "No requests right now." : "No requests match “\(searchText)”.")
                        .font(.appSystem(size: 15))
                        .foregroundColor(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(shown) { hit in
                    NavigationLink(destination: DMThreadView(counterpartyPubkey: hit.id, openAt: hit.messageID)
                        .environmentObject(nostrService)
                        .environmentObject(configService)) {
                        ConversationRow(conversation: hit.conversation, nostrService: nostrService, preview: hit.excerpt,
                                        loadPicture: false)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.platformSecondaryGroupedBackground)
                    .listRowSeparator(.hidden)
                }
            } footer: {
                Text("These people are outside your Web of Trust, so their messages never notify you. Reply to move a conversation to your inbox.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .navigationTitle("Requests")
        .searchable(text: $searchText, prompt: "Search requests")
    }
}

// MARK: - Two-pane (iPad)

enum DMInboxMetrics {
    /// Below this the conversation column would be narrower than an iPhone's.
    static let minTwoPaneWidth: CGFloat = 700
    static let listWidth: CGFloat = 340
}

extension DMInboxView {
    /// Nothing is opened for the reader: opening a conversation marks it read,
    /// so picking one on their behalf would clear an unread they haven't seen.
    var twoPaneView: some View {
        HStack(spacing: 0) {
            // The tray swaps this column between the inbox and Requests, a
            // relay fills it with its chats, a search with hits from all.
            VStack(spacing: 0) {
            if isSearching {
                DMSearchResultsList(
                    hits: DMSearchHits.find(searchText, inbox: dmService.visibleConversations,
                                            requests: dmService.requestConversations,
                                            profiles: nostrService.profiles),
                    query: searchText,
                    selection: $selectedConversation)
            } else if showingRequestsInPane {
                requestsPane
            } else if let paneRelay {
                RelayChatsPaneBar(relay: paneRelay, onBack: { self.paneRelay = nil }) { ref in
                    if let ref { selectedConversation = MessagesChat.tag(ref) }
                }
                RelayChatsList(relay: paneRelay, selected: selectedConversation.flatMap(groupTagged)) {
                    openJoined($0, from: paneRelay)
                }
                .id(paneRelay)
            } else {
                inboxList
            }
            }
            .frame(width: DMInboxMetrics.listWidth)

            Divider()

            Group {
                if let tag = selectedConversation, let ref = groupTagged(tag) {
                    GroupChatView(ref: ref, openAt: DMSearchHits.openAt(tag, query: searchText, profiles: nostrService.profiles))
                        .environmentObject(nostrService)
                        .id(tag)
                } else if let pubkey = selectedConversation, !pubkey.hasPrefix("group:") {
                    DMThreadView(counterpartyPubkey: pubkey,
                                 openAt: DMSearchHits.openAt(pubkey, query: searchText, profiles: nostrService.profiles))
                        .environmentObject(nostrService)
                        .environmentObject(configService)
                        .id(pubkey)
                } else {
                    ContentUnavailableView(
                        "No Conversation Selected",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Pick a conversation to read it here.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
    }

    private var requestsPane: some View {
        List(selection: $selectedConversation) {
            Section {
                ForEach(dmService.requestConversations) { conversation in
                    ConversationRow(conversation: conversation, nostrService: nostrService, loadPicture: false)
                        .tag(conversation.id)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                }
            } header: {
                Text("Requests").font(.appSystem(size: 13, weight: .semibold))
            } footer: {
                Text(dmService.requestConversations.isEmpty
                     ? "No requests right now."
                     : "These people are outside your Web of Trust, so their messages never notify you. Reply to move a conversation to your inbox.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { dmService.refresh() }
    }
}

// MARK: - Conversation Row

struct ConversationRow: View {
    let conversation: DMConversation
    let nostrService: NostrService
    /// Shown instead of the latest message (a search hit's matched words).
    var preview: String? = nil
    /// False for a Request: the sender is outside your web, so their picture
    /// is not fetched and their constellation is drawn instead.
    var loadPicture = true

    private var counterpartyProfile: FeedProfile? {
        nostrService.profiles[conversation.id]
    }

    private var counterpartyName: String {
        if DMRoom.isRoom(conversation.id) {
            return DMRoomAvatar.title(DMRoom.members(conversation.id), profiles: nostrService.profiles)
        }
        return counterpartyProfile?.shownName ?? String(conversation.id.prefix(8)) + "…"
    }

    private var lastMessagePreview: String {
        if let preview { return CleanMode.shown(preview) }
        // Words only: no link's code, no locked photo's key.
        let last = conversation.lastMessage
        let message = CleanMode.shown(MessagePreview.text(last?.content ?? "", replyTo: last?.replyTo, profiles: nostrService.profiles))
        if message.isEmpty {
            return String(localized: "dm.inbox.noContent")
        }
        return message.prefix(60).trimmingCharacters(in: .whitespaces) + (message.count > 60 ? "…" : "")
    }

    private var lastMessageTime: String {
        guard let lastMessage = conversation.lastMessage else { return "" }
        return InboxTime.text(lastMessage.timestamp)
    }

    private var hasUnread: Bool {
        conversation.unreadCount > 0
    }

    var body: some View {
        HStack(spacing: 14) {
            if DMRoom.isRoom(conversation.id) {
                DMRoomAvatar(members: DMRoom.members(conversation.id), profiles: nostrService.profiles, load: loadPicture)
            } else {
                AvatarView(url: counterpartyProfile?.pictureURL, pubkey: conversation.id, size: 52, load: loadPicture)
                    .clipShape(Circle())
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(counterpartyName)
                        .font(.appSystem(size: 15, weight: hasUnread ? .bold : .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    Text(lastMessageTime)
                        .font(.appSystem(size: 12, weight: .regular))
                        .foregroundColor(hasUnread ? .accentText : .secondary)
                }

                Text(lastMessagePreview)
                    .font(.appSystem(size: 13, weight: hasUnread ? .medium : .regular))
                    .foregroundColor(hasUnread ? .primary.opacity(0.8) : .secondary)
                    .lineLimit(preview == nil ? 1 : 2)
            }

            UnreadCount(count: conversation.unreadCount)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        // A name, not `abcd1234…`, for someone whose profile isn't loaded
        // yet (B6). Queued and batched by NostrService.
        .onAppear { nostrService.fetchMissingProfiles(for: DMRoom.members(conversation.id)) }
    }
}

#Preview {
    DMInboxView()
        .environmentObject(NostrService.shared)
        .environmentObject(ConfigService.shared)
}
