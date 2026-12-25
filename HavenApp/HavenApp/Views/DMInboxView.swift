import SwiftUI

/// The inbox: the Messages tab (Logen 2026-12-02: it took Search's place in
/// the dock, rail and Mac sidebar). On iOS it sits in the tab's navigation
/// stack; on the Mac it brings its own.
/// A conversation asked for (a tapped notification, Your space) comes
/// through `DMInboxRoute`.
struct DMInboxView: View {
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @StateObject private var dmService = DMService.shared
    @ObservedObject private var route = DMInboxRoute.shared
    @ObservedObject private var groups = GroupService.shared
    /// "Join a group" sheet, and the group it joined, pushed on arrival (A3).
    @State private var showingJoinGroup = false
    @State private var showingCreateGroup = false
    @State private var openedGroup: GroupRef?
    @ObservedObject private var groupSeen = GroupSeenStore.shared
    /// Direct | Groups, the last one picked (Logen 2026-12-03).
    @AppStorage("messages.tab") private var tabRaw = MessagesTab.direct.rawValue
    var tab: MessagesTab { MessagesTab.restored(tabRaw) }
    private var tabBinding: Binding<MessagesTab> {
        Binding(get: { tab }, set: { tabRaw = $0.rawValue })
    }

    @State private var openedConversation: String?
    /// The conversation open in the right pane of the iPad's two-pane inbox.
    @State private var selectedConversation: String?
    @State private var showingDMThread = false
    @State private var showingCompose = false
    /// The inbox's own width: a two-pane layout needs room for both, which a
    /// regular size class alone doesn't promise (Split View, Slide Over).
    @State private var paneWidth: CGFloat = 0
    /// Messages search, over names and decrypted text on this device only.
    @State private var searchText = ""
    /// The search field shows only after the magnifying glass is tapped.
    @State private var searchShown = false
    /// Requests pushed over the list (iPhone, Mac).
    @State private var showingRequests = false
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
        tabRaw = MessagesTab.direct.rawValue
        if usesTwoPane {
            selectedConversation = pubkey
        } else {
            openedConversation = pubkey
        }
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

    /// Changes when the account, its groups or which of them have loaded change.
    private var loadedGroupsKey: [String] {
        [groups.account] + groups.entries.filter { groups.states[$0.ref]?.loaded == true }.map(\.ref.canonicalId)
    }

    /// Direct | Groups, top-left: in the navigation bar on iOS, a header
    /// row over the list on the Mac, as the Feed's picker sits.
    var tabBar: some View {
        MessagesPickerMenu(selection: tabBinding,
                           directUnread: dmService.totalUnreadCount > 0,
                           groups: groups.entries.map { entry in
                               .init(ref: entry.ref,
                                     name: GroupService.displayName(entry, state: groups.states[entry.ref]),
                                     unread: groupSeen.isLoudUnread(entry.ref, account: groups.account, groups: groups))
                           },
                           openGroup: openGroup)
    }

    /// A group picked in the top-left menu: the Groups list behind it, the
    /// chat pushed over it (or in the iPad's right pane).
    private func openGroup(_ ref: GroupRef) {
        tabRaw = MessagesTab.groups.rawValue
        showingRequestsInPane = false
        if usesTwoPane {
            selectedConversation = GroupInboxSection.tag(ref)
        } else {
            openedConversation = nil
            openedGroup = ref
        }
    }

    /// A list picked from the Messages tab's swipe-up menu (the dock). The
    /// pick lands on that list as it is: Requests, the new message sheet and
    /// a typed search close, so nothing hides or filters it.
    private func show(_ list: MessagesDockMenu.Pick) {
        showingRequests = false
        showingRequestsInPane = false
        showingDMThread = false
        showingCompose = false
        searchText = ""
        searchShown = false
        switch list {
        case .direct:
            tabRaw = MessagesTab.direct.rawValue
            openedGroup = nil
            openedConversation = nil
            selectedConversation = nil
        case .group(let ref):
            openGroup(ref)
        case .allGroups:
            tabRaw = MessagesTab.groups.rawValue
            openedGroup = nil
            openedConversation = nil
            selectedConversation = nil
        }
    }

    private var isSearching: Bool { !DMSearch.normalizedQuery(searchText).isEmpty }

    /// The tray in the top-right: Requests pushed, or swapped into the iPad's left pane.
    private var requestsButton: some View {
        DMRequestsButton(isActive: usesTwoPane && showingRequestsInPane) {
            tabRaw = MessagesTab.direct.rawValue
            if usesTwoPane { showingRequestsInPane.toggle() } else { showingRequests = true }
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
            .navigationDestination(isPresented: $showingRequests) {
                DMRequestsView()
                    .environmentObject(nostrService)
                    .environmentObject(configService)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
            // Rotating, or resizing in Split View, moves the open conversation
            // between the right pane and the pushed stack instead of losing it.
            .onChange(of: usesTwoPane) { _, twoPane in
                if twoPane, let pushed = openedConversation {
                    openedConversation = nil
                    selectedConversation = pushed
                } else if !twoPane, let selected = selectedConversation {
                    selectedConversation = nil
                    openedConversation = selected
                }
            }
            .navigationDestination(item: $openedGroup) { ref in
                GroupChatView(ref: ref)
                    .environmentObject(nostrService)
                    // Another chat opened over this one starts afresh, as in the two-pane view.
                    .id(ref)
            }
            .sheet(isPresented: $showingJoinGroup) {
                GroupJoinSheet { ref in
                    DispatchQueue.main.async {
                        tabRaw = MessagesTab.groups.rawValue
                        if usesTwoPane { selectedConversation = GroupInboxSection.tag(ref) } else { openedGroup = ref }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 360)
                #endif
            }
            .sheet(isPresented: $showingCreateGroup) {
                GroupCreateSheet { ref in
                    DispatchQueue.main.async {
                        tabRaw = MessagesTab.groups.rawValue
                        if usesTwoPane { selectedConversation = GroupInboxSection.tag(ref) } else { openedGroup = ref }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 520)
                #endif
            }
            .navigationDestination(item: $openedConversation) { pubkey in
                DMThreadView(counterpartyPubkey: pubkey)
                    .environmentObject(nostrService)
                    .environmentObject(configService)
                    .id(pubkey)
            }
            // Switching account closes the open chat, Requests and the new
            // message sheet, so nothing of the old account's stays open (A5).
            .onChange(of: configService.activeAccountHexPubkey) { _, _ in
                openedConversation = nil
                selectedConversation = nil
                showingDMThread = false
                showingCompose = false
                showingRequests = false
                showingRequestsInPane = false
                searchText = ""
                searchShown = false
                showingJoinGroup = false
                showingCreateGroup = false
                openedGroup = nil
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
                ToolbarItem(placement: .topBarLeading) { tabBar }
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

                        DMRequestsButton(size: 15) {
                            showingRequests = true
                        }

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

    // MARK: - DM Content

    /// Messages the signer has not opened yet. Without this they were simply
    /// missing: the notification arrived, the inbox showed nothing.
    @ViewBuilder
    private var signerWaitingBanner: some View {
        let count = dmService.waitingForSignerCount
        if count > 0 {
            HStack(spacing: 10) {
                Image(systemName: "key.horizontal")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.orange)
                Text(count == 1
                     ? "1 message is waiting for your signer to open it."
                     : "\(count) messages are waiting for your signer to open them.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Retry") { dmService.retryWaitingForSigner() }
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(0.12))
        }
    }

    @ViewBuilder
    private var dmContentView: some View {
        dmContentList
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    #if os(macOS)
                    tabBar
                    Divider()
                    #endif
                    if tab == .direct { signerWaitingBanner }
                }
            }
            .onChange(of: tabRaw) { _, _ in if tab == .groups { showingRequestsInPane = false } }
            // A group's history is taken as read the first time it loads.
            .onChange(of: loadedGroupsKey, initial: true) { _, _ in
                groupSeen.baselineLoaded(account: groups.account, groups: groups)
            }
    }

    @ViewBuilder
    private var dmContentList: some View {
        // iPad two-pane searches inside its left column (twoPaneView), so a
        // picked hit opens in the right pane.
        if isSearching && !usesTwoPane {
            DMSearchResultsList(
                hits: DMSearchHits.find(searchText, inbox: dmService.visibleConversations,
                                        requests: dmService.requestConversations,
                                        profiles: nostrService.profiles),
                query: searchText,
                selection: usesTwoPane ? $selectedConversation : nil)
        } else if tab == .direct && dmService.isLoading && dmService.conversations.isEmpty && !isSearching {
            // Still coming in: not "No Messages Yet" on launch, a switch or
            // while the relays don't answer (B7).
            DMInboxLoadingView()
        } else if tab == .direct && dmService.visibleConversations.isEmpty
                    && !(usesTwoPane && (showingRequestsInPane || isSearching)) {
            GeometryReader { geometry in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 20) {
                        Spacer()

                        ZStack {
                            Circle()
                                .fill(Color.havenPurple.opacity(0.08))
                                .frame(width: 100, height: 100)
                            Circle()
                                .fill(Color.havenPurple.opacity(0.05))
                                .frame(width: 130, height: 130)
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.appSystem(size: 36, weight: .light))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [.accentText, .havenPurpleLight],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }

                        VStack(spacing: 8) {
                            Text(String(localized: "dm.inbox.empty.title"))
                                .font(.appSystem(size: 18, weight: .semibold))
                                .foregroundColor(.primary)
                            Text(String(localized: "dm.inbox.empty.subtitle"))
                                .font(.appSystem(size: 14))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(2)
                        }

                        // Requests left the list for the tray: an empty inbox
                        // must still say when some are waiting there.
                        // No count (Logen, 2026-11-04): requests carry no number anywhere.
                        if !dmService.requestConversations.isEmpty {
                            Button {
                                if usesTwoPane { showingRequestsInPane = true } else { showingRequests = true }
                            } label: {
                                Label("Requests are waiting", systemImage: "tray")
                                    .font(.appSystem(size: 15, weight: .semibold))
                                    .foregroundColor(.accentText)
                            }
                            .buttonStyle(.plain)
                        }

                        DMMutedWordsRow(dmService: dmService)
                            .frame(maxWidth: 360)
                            .padding(.horizontal, 24)

                        Spacer()
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
                .refreshable {
                    dmService.refresh()
                }
            }
            .background(Color.platformWindowBackground.ignoresSafeArea())
        } else if usesTwoPane {
            twoPaneView
        } else {
            ScrollViewReader { proxy in
            List {
                if tab == .groups {
                    GroupInboxSection(groups: groups, onJoin: { showingJoinGroup = true },
                                      onCreate: { showingCreateGroup = true })
                } else {
                ForEach(dmService.visibleConversations) { conversation in
                    NavigationLink(destination: DMThreadView(counterpartyPubkey: conversation.id)
                        .environmentObject(nostrService)
                        .environmentObject(configService)) {
                        ConversationRow(conversation: conversation, nostrService: nostrService)
                    }
                    .id(conversation.id)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.platformSecondaryGroupedBackground)
                    .listRowSeparator(.hidden)
                }
                DMMutedWordsRow(dmService: dmService)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.platformWindowBackground.ignoresSafeArea())
            .refreshable {
                dmService.refresh()
            }
            // Tapping the Messages tab again scrolls the inbox to its top.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("MessagesScrollToTop"))) { _ in
                let first = tab == .groups ? GroupInboxSection.joinRowId : dmService.visibleConversations.first?.id
                guard let first else { return }
                withAnimation(Motion.scrollJump) { proxy.scrollTo(first, anchor: .top) }
            }
            }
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
                    NavigationLink(destination: DMThreadView(counterpartyPubkey: hit.id)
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
            // The tray swaps this column between the inbox and Requests;
            // a search fills it with hits from both. Direct | Groups is
            // in the navigation bar's top-left.
            VStack(spacing: 0) {
            if isSearching {
                DMSearchResultsList(
                    hits: DMSearchHits.find(searchText, inbox: dmService.visibleConversations,
                                            requests: dmService.requestConversations,
                                            profiles: nostrService.profiles),
                    query: searchText,
                    selection: $selectedConversation)
            } else {
                List(selection: $selectedConversation) {
                    if tab == .groups && !showingRequestsInPane {
                        GroupInboxSection(groups: groups, selectable: true, onJoin: { showingJoinGroup = true },
                                          onCreate: { showingCreateGroup = true })
                    } else {
                    Section {
                        ForEach(showingRequestsInPane ? dmService.requestConversations : dmService.visibleConversations) { conversation in
                            ConversationRow(conversation: conversation, nostrService: nostrService,
                                            loadPicture: !showingRequestsInPane)
                                .tag(conversation.id)
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowSeparator(.hidden)
                        }
                    } header: {
                        if showingRequestsInPane {
                            Text("Requests").font(.appSystem(size: 13, weight: .semibold))
                        }
                    } footer: {
                        if !showingRequestsInPane {
                            DMMutedWordsRow(dmService: dmService)
                        }
                        if showingRequestsInPane {
                            Text(dmService.requestConversations.isEmpty
                                 ? "No requests right now."
                                 : "These people are outside your Web of Trust, so their messages never notify you. Reply to move a conversation to your inbox.")
                                .font(.appSystem(size: 13))
                                .foregroundColor(.secondary)
                        }
                    }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable {
                    dmService.refresh()
                }
            }
            }
            .frame(width: DMInboxMetrics.listWidth)

            Divider()

            Group {
                if let tag = selectedConversation,
                   let entry = groups.entries.first(where: { GroupInboxSection.tag($0.ref) == tag }) {
                    GroupChatView(ref: entry.ref)
                        .environmentObject(nostrService)
                        .id(tag)
                } else if let pubkey = selectedConversation, !pubkey.hasPrefix("group:") {
                    DMThreadView(counterpartyPubkey: pubkey)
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
        // A locked photo reads "Photo", never its link and key (DMFile).
        let raw = DMFile.displayText(conversation.lastMessage?.content ?? "")
        let message = CleanMode.shown(MessageMentions.plain(raw, names: MessageMentions.known(in: raw, profiles: nostrService.profiles)))
        if message.isEmpty {
            return String(localized: "dm.inbox.noContent")
        }
        return message.prefix(60).trimmingCharacters(in: .whitespaces) + (message.count > 60 ? "…" : "")
    }

    private var lastMessageTime: String {
        guard let lastMessage = conversation.lastMessage else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: lastMessage.timestamp, relativeTo: Date())
    }

    private var hasUnread: Bool {
        conversation.unreadCount > 0
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .topTrailing) {
                if DMRoom.isRoom(conversation.id) {
                    DMRoomAvatar(members: DMRoom.members(conversation.id), profiles: nostrService.profiles, load: loadPicture)
                } else {
                    AvatarView(url: counterpartyProfile?.pictureURL, pubkey: conversation.id, size: 52, load: loadPicture)
                        .clipShape(Circle())
                }

                if hasUnread {
                    Circle()
                        .fill(Color.havenPurple)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2)
                        )
                        .offset(x: 2, y: -1)
                }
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

                HStack(spacing: 8) {
                    Text(lastMessagePreview)
                        .font(.appSystem(size: 13, weight: hasUnread ? .medium : .regular))
                        .foregroundColor(hasUnread ? .primary.opacity(0.8) : .secondary)
                        .lineLimit(2)

                    if conversation.unreadCount > 1 {
                        Spacer(minLength: 0)

                        Text("\(conversation.unreadCount)")
                            .font(.appSystem(size: 11, weight: .bold))
                            .foregroundColor(.onAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.havenPurple)
                            .clipShape(Capsule())
                    }
                }
            }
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
