import Foundation

/// Group chat notices (Logen 2026-12-06): a group message gets the same
/// in-app pill and system alert as a DM, titled with the group's name.
///
/// DMs come in through the embedded relay's `🔔NOTIFY|` markers; group
/// messages never reach that relay (GroupService has its own sockets), so
/// GroupService calls in here for each new message it shows. The DM switch
/// and "Show message text" govern both.
extension LocalNotificationService {
    /// A chat message new to `ref`'s timeline. `live`: it came after the
    /// group's history finished loading.
    func groupMessageArrived(_ message: GroupMessage, ref: GroupRef, live: Bool) {
        let groups = GroupService.shared
        let account = groups.account
        guard !account.isEmpty, live else { return }
        let config = ConfigService.shared.config
        let npub = config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
        guard config.enablePushNotifications || appInForeground,
              PushNotificationService.shared.preferencesForAccount(npub).dms else { return }

        let arrival = GroupAlertRule.arrival(
            sender: message.senderPubkey, createdAt: message.createdAt, isFromMe: message.isFromMe, live: live,
            seen: GroupSeenStore.shared.seen(ref, account: account),
            ownAccounts: ConfigService.shared.allAccountHexes,
            blocked: ConfigService.shared.blockedHexPubkeys(forAccount: npub),
            onScreen: appInForeground && GroupChatPresence.shared.showing == ref)
        guard arrival != .none,
              !MuteListStore.shared.list(forHex: account).hides(id: message.id, content: message.content, tags: []),
              // This group's own setting (Group info / long-press): muted or Mentions only.
              GroupMuteRule.alerts(GroupMuteStore.shared.setting(ref, account: account), now: GroupMuteStore.now,
                                   mentionsMe: GroupMuteRule.mentions(message.content, me: account))
        else { return }
        // The open chat shows the message itself: only the sound.
        if arrival == .ping { playSound(); return }

        Task { @MainActor in
            // Someone outside your web folds here as in the chat (GroupWebFold):
            // the fold label instead of their words, and their picture is not loaded.
            let fold = GroupWebFold.fold(id: message.id, sender: message.senderPubkey, fromMe: message.isFromMe,
                                         content: message.content, replyTo: message.replyTo,
                                         in: FeedService.shared.feedGate, me: account, revealed: [])
            await Self.awaitAuthor(message.senderPubkey, avatar: fold == .shown)
            guard GroupService.shared.account == account else { return }
            let title = CleanMode.shown(GroupAlertRule.title(groupName: groups.displayName(ref)))
            let sender = (NostrService.shared.profiles[message.senderPubkey]?.bestName).map(CleanMode.shown)
            let text: String
            if fold == .shown {
                text = MessagePreview.text(message.content, replyTo: message.replyTo, types: message.mediaTypes,
                                           profiles: NostrService.shared.profiles)
            } else {
                let parts = DMAttachment.split(message.content, withVideos: true, types: message.mediaTypes)
                text = GroupWebFold.outsideLine(fold, content: message.content, hasText: !parts.text.isEmpty,
                                                photos: parts.images.count, videos: parts.videos.count)
            }
            let body = CleanMode.shown(GroupAlertRule.body(senderName: sender, text: text,
                                                           showsText: config.showDMTextInNotifications))
            let carried: [String: String] = [GroupAlertRule.relayKey: ref.relayURL,
                                             GroupAlertRule.groupIdKey: ref.groupId,
                                             GroupAlertRule.nameKey: title]
            if appInForeground {
                showInAppBanner(id: message.id, type: GroupAlertRule.type, title: title, body: body, npub: npub,
                                carried: carried, fileIfMissed: carried)
            } else {
                post(id: message.id, type: GroupAlertRule.type, title: title, body: body, npub: npub, extra: carried)
            }
        }
    }

    /// A tapped group notice: the Messages tab, on that group's chat. The
    /// group comes from the alert's userInfo; a Mac tap, which passes none,
    /// finds it by the message.
    static func openGroup(_ carried: [AnyHashable: Any], messageId: String) {
        let ref = carriedGroup(carried) ?? GroupService.shared.states.first { _, state in
            state.timeline.contains(messageId)
        }?.key
        // The list first: the shell's open(nil) on the notification below leaves it.
        if let ref { DMInboxRoute.shared.open(.group(ref)) }
        NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
    }

    private static func carriedGroup(_ carried: [AnyHashable: Any]) -> GroupRef? {
        guard let relay = carried[GroupAlertRule.relayKey] as? String,
              let id = carried[GroupAlertRule.groupIdKey] as? String,
              case .success(let ref) = GroupRef.make(relay: relay, groupId: id,
                                                     allowLoopbackWS: GroupService.allowLoopback)
        else { return nil }
        return ref
    }
}

/// The group chat on screen, if any, so a message there only pings.
@MainActor
final class GroupChatPresence {
    static let shared = GroupChatPresence()
    private(set) var showing: GroupRef?

    func appeared(_ ref: GroupRef) { showing = ref }
    func disappeared(_ ref: GroupRef) { if showing == ref { showing = nil } }
}
