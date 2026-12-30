import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

@MainActor
class PendingPostManager: ObservableObject {
    static let shared = PendingPostManager()

    enum ActionType: Equatable {
        case reply, quote, newPost, repost, delete

        var label: String {
            switch self {
            case .reply:   return "Replying"
            case .quote:   return "Quoting"
            case .newPost: return "Posting"
            case .repost:  return "Reposting"
            case .delete:  return "Deleting"
            }
        }

        var icon: String {
            switch self {
            case .reply:   return "arrowshape.turn.up.left.fill"
            case .quote:   return "quote.bubble.fill"
            case .newPost: return "paperplane.fill"
            case .repost:  return "arrow.2.squarepath"
            case .delete:  return "trash.fill"
            }
        }

        /// The choices offered in Settings. 0 = Off: no pill, no undo.
        static let countdownChoices: [Double] = [0, 5, 10]
        static let countdownDefault: Double = 5
        static let countdownKey = "post.sendDelaySeconds"

        /// The user's send delay, read fresh for each action so a change in
        /// Settings applies to the next post without a relaunch.
        static var countdownDuration: Double {
            let stored = UserDefaults.standard.object(forKey: countdownKey) as? Double
            guard let stored, countdownChoices.contains(stored) else { return countdownDefault }
            return stored
        }

        var canEdit: Bool { self != .repost && self != .delete }

        /// Shown once a relay has taken the event.
        var doneLabel: String {
            switch self {
            case .reply:   return "Replied"
            case .quote:   return "Quoted"
            case .newPost: return "Posted"
            case .repost:  return "Reposted"
            case .delete:  return "Deleted"
            }
        }
    }

    /// What happened after the countdown: sending, then either a relay took it
    /// (green) or none confirmed it after the retries (grey, not red: it was
    /// sent, and a slow relay is not a failed post).
    struct Confirmation: Identifiable, Equatable {
        /// `notSent`: undone, or the account changed during the countdown, so
        /// it was not sent as the new one. `draftKept`: a post's draft is still saved.
        enum State: Equatable { case sending, confirmed, unconfirmed, notSent(PendingActionFlush.NotSentReason, draftKept: Bool) }
        let id = UUID()
        let actionType: ActionType
        var state: State
    }

    struct EditRequest: Identifiable {
        let id = UUID()
        let content: String
        let replyTo: FeedNote?
        let quoteTo: FeedNote?
        /// The saved draft backing the post being edited, so the reopened composer
        /// reuses it instead of leaking an orphan and generating a fresh draft.
        let draftId: String?
        /// The post's hosted photos, reattached so they are not bare links.
        var media: [PendingPostEdit.Media] = []
        /// A Relays-feed post keeps going only to its relays after an edit.
        var targetRelays: [String]? = nil
    }

    @Published var isShowing = false
    @Published var actionType: ActionType?
    @Published var timeRemaining: Double = 5.0
    /// The length of the countdown in flight, so the pill's bar is scaled to
    /// the delay this action started with, not whatever Settings says now.
    @Published var totalTime: Double = 5.0
    @Published var editRequest: EditRequest?
    @Published var confirmation: Confirmation?

    private var bannerNoteId: String?
    private var pendingEvent: NostrEvent?
    private var pendingContent: String = ""
    private var pendingReplyTo: FeedNote?
    private var pendingQuoteTo: FeedNote?
    private var pendingDraftId: String?
    private var pendingTargetRelays: [String]?
    private var countdown: Task<Void, Never>?
    /// What the countdown in flight runs when it ends, and the account it was
    /// queued under, so a new action can send it at once (`clearPrevious`).
    private var pendingCompletion: (@MainActor () async -> Void)?
    private var pendingQueuedAccount = ""
    private var cancellables = Set<AnyCancellable>()

    private init() {
        // Cancel any pending post when the active account switches,
        // preventing a post composed under one account from being
        // published under a different account's signing key.
        // The post is kept as a draft and the user is told it was not sent.
        ConfigService.shared.activeAccountSwitches
            .sink { [weak self] _ in
                self?.cancelForAccountSwitch()
            }
            .store(in: &cancellables)
    }

    /// `draftId`, when provided, is the saved draft backing this post. It is deleted only
    /// once the post actually broadcasts (after the countdown) — not at hand-off — so a crash
    /// or cancel during the pending window leaves the user's text recoverable.
    /// `targetRelays` (a post from the Relays feed): sent to exactly those
    /// relays, never `postEvent` (`PostRoute`, `StrictRelayPost`).
    func startPost(event: NostrEvent, content: String, replyTo: FeedNote?, quoteTo: FeedNote?, nostrService: NostrService,
                   draftId: String? = nil, targetRelays: [String]? = nil) {
        clearPrevious()
        let type: ActionType = replyTo != nil ? .reply : quoteTo != nil ? .quote : .newPost
        pendingEvent = event
        pendingContent = content
        pendingReplyTo = replyTo
        pendingQuoteTo = quoteTo
        pendingDraftId = draftId
        pendingTargetRelays = targetRelays
        bannerNoteId = event.id
        actionType = type
        let duration = showBanner()
        beginCountdown(duration: duration) {
            // Past the countdown the post is committed: it is no longer the
            // pending one. Left set, the next post, repost or delete ran
            // clearPrevious() on it and removed this already-sent post from
            // the feed, so your previous reply vanished from its thread.
            if self.pendingEvent?.id == event.id {
                self.pendingEvent = nil
            }
            let confirmationId = self.beginConfirmation(type)
            switch PostRoute.decide(targetRelays: targetRelays) {
            case .only(let relays):
                self.sendOnly(event, to: relays, confirmationId: confirmationId, draftId: draftId, nostrService: nostrService)
            case .normal:
                nostrService.postEvent(event) { outcome in
                    self.finishConfirmation(confirmationId, outcome: outcome)
                }
                // The note is now broadcasting — safe to drop its draft.
                if let draftId {
                    await DraftService.shared.deleteDraft(id: draftId)
                }
            }
        }
    }

    func startRepost(sourceNote: FeedNote, nostrService: NostrService) {
        clearPrevious()
        pendingContent = ""
        pendingReplyTo = nil
        pendingQuoteTo = nil
        bannerNoteId = sourceNote.id
        actionType = .repost
        let duration = showBanner()

        // NIP-18: always repost the ORIGINAL event, not a repost wrapper.
        // For kind 6 notes, repostedEventId points to the original kind 1 event
        // (the only kind this app has ever wrapped in kind 6).
        let originalId = sourceNote.repostedEventId ?? sourceNote.id
        // A bare repost still carries the reposter's pubkey; only an embedded
        // one was swapped to the inner author.
        let originalPubkey = FeedService.shared.originalNote(for: sourceNote).pubkey
        let originalKind = sourceNote.repostedEventId != nil ? 1 : sourceNote.kind
        let queuedAccount = ConfigService.shared.activeAccountHexPubkey

        beginCountdown(duration: duration) {
            let confirmationId = self.beginConfirmation(.repost)
            // NIP-18: content SHOULD be the stringified JSON of the reposted event.
            // Look up from FeedService's raw event cache (includes sig for verification).
            let embedded = FeedService.shared.rawEventCache[originalId] ?? ""

            // NIP-18: e tag MUST include a relay URL as its third entry. The
            // reposting account's own relay: an owner's relay in a second
            // account's repost would tie the two together (#3939).
            let relayHint = ConfigService.shared.config.feedRelays(forAccount: queuedAccount).first
                ?? ConfigService.shared.config.blastrRelays(forAccount: queuedAccount).first
                ?? ConfigService.shared.config.replyRelayHint

            // NIP-18: kind 6 is reserved for reposting kind-1 notes. Anything else
            // (e.g. a kind-30023 long-form article) needs kind 16 with a "k" tag
            // naming the original kind, or most clients will reject/ignore it.
            let repostKind = originalKind == 1 ? 6 : 16
            var tags: [[String]] = [["e", originalId, relayHint], ["p", originalPubkey]]
            if repostKind == 16 {
                tags.append(["k", String(originalKind)])
            }

            let powSnap = PowPreferences.snapshot()
            let powDiff = powSnap.noteEnabled ? powSnap.noteDifficulty : 0
            if let signed = await nostrService.mineAndSignEventAsync(
                kind: repostKind, content: embedded,
                tags: tags,
                difficulty: powDiff
            ), signed.pubkey.lowercased() == queuedAccount {
                // Mining can take seconds; one signed as an account switched
                // to meanwhile is dropped, not sent, and not marked reposted.
                nostrService.postEvent(signed) { outcome in
                    self.finishConfirmation(confirmationId, outcome: outcome)
                }
                FeedService.shared.repostedEventIds.insert(originalId)
                FeedService.shared.saveInteractionState()
            } else {
                self.finishConfirmation(confirmationId, outcome: nil)
            }
        }
    }

    func startDelete(noteId: String, nostrService: NostrService, feedService: FeedService) {
        clearPrevious()
        pendingContent = ""
        pendingReplyTo = nil
        pendingQuoteTo = nil
        bannerNoteId = noteId
        actionType = .delete
        let duration = showBanner()

        beginCountdown(duration: duration) {
            nostrService.deleteNote(id: noteId)
            feedService.removeNote(id: noteId)
        }
    }

    /// The account changed while an action counted down. It is not sent: a
    /// repost or delete would be signed by the new account, and a signed post
    /// would go to the new account's relays. A post's draft stays saved.
    private func cancelForAccountSwitch() {
        guard countdown != nil, let type = actionType else { return cancel() }
        let draftKept = pendingDraftId != nil
        cancel()
        showNotSent(type, .switchedAccounts, draftKept: draftKept)
    }

    /// Undo on the pill. A post goes back to Drafts, and the pill says so; an
    /// undone repost or delete leaves nothing behind to tell about.
    func undo() {
        let type = actionType
        let draftKept = pendingDraftId != nil
        cancel()
        if let type, draftKept { showNotSent(type, .undone, draftKept: true) }
    }

    private func showNotSent(_ type: ActionType, _ reason: PendingActionFlush.NotSentReason, draftKept: Bool) {
        let notice = Confirmation(actionType: type, state: .notSent(reason, draftKept: draftKept))
        withAnimation(Motion.bannerIn) { confirmation = notice }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard self?.confirmation?.id == notice.id else { return }
            withAnimation(Motion.bannerOut) { self?.confirmation = nil }
        }
    }

    /// A post that will not be sent (undone, edited, or cancelled by a
    /// switch) comes off the feed and off your profile.
    private static func withdraw(_ id: String) {
        FeedService.shared.removeNote(id: id)
        NotificationCenter.default.post(name: .havenOwnEventsDeleted, object: Set([id]))
    }

    func cancel() {
        countdown?.cancel()
        countdown = nil
        pendingCompletion = nil
        endBackgroundTaskIfNeeded()
        if let event = pendingEvent {
            Self.withdraw(event.id)
        }
        pendingEvent = nil
        pendingDraftId = nil
        withAnimation(Motion.bannerOut) {
            isShowing = false
            actionType = nil
        }
        bannerNoteId = nil
    }

    /// Hides the countdown banner without touching the pending action — the
    /// swipe-up gesture on the pill. The countdown Task, its background-task
    /// assertion, and the eventual broadcast all continue untouched; the user is
    /// saying "I'm not going to undo this, stop covering my screen", which is
    /// the opposite of `cancel()`.
    func dismissBanner() {
        guard isShowing else { return }
        withAnimation(Motion.bannerOut) {
            isShowing = false
        }
    }

    func requestEdit() {
        let replyTo = pendingReplyTo
        let quoteTo = pendingQuoteTo
        // The composer adds the quote line again on Post (PendingPostEdit).
        let content = PendingPostEdit.editableText(pendingContent, quotedNevent: quoteTo?.nevent)
        let media = PendingPostEdit.media(fromTags: pendingEvent?.tags ?? [], in: content)
        countdown?.cancel()
        countdown = nil
        pendingCompletion = nil
        endBackgroundTaskIfNeeded()
        if let event = pendingEvent {
            Self.withdraw(event.id)
        }
        pendingEvent = nil
        withAnimation(Motion.bannerOut) {
            isShowing = false
            actionType = nil
        }
        bannerNoteId = nil
        let draftId = pendingDraftId
        pendingDraftId = nil
        editRequest = EditRequest(content: content, replyTo: replyTo, quoteTo: quoteTo, draftId: draftId, media: media,
                                  targetRelays: pendingTargetRelays)
    }

    /// A Relays-feed post: only the picked relays. The draft goes once one
    /// of them takes it, and the post joins the Relays feed from the event
    /// that relay accepted; none taking it keeps the draft and says why.
    private func sendOnly(_ event: NostrEvent, to relays: [String], confirmationId: UUID, draftId: String?,
                          nostrService: NostrService) {
        StrictRelayPost.send(event, to: relays, nostrService: nostrService) { result in
            self.finishConfirmation(confirmationId, outcome: result.accepted ? .accepted : .refused)
            if result.accepted {
                let note = FeedNote(
                    id: event.id, pubkey: event.pubkey, content: event.content,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                    tags: event.tags, kind: event.kind)
                RelaysFeedModel.shared.insertPosted(note)
                GroupsFeedModel.shared.insertPosted(note, relays: relays)
                if let draftId { Task { await DraftService.shared.deleteDraft(id: draftId) } }
            } else {
                ErrorNotificationManager.shared.show(result.failureMessage)
            }
        }
    }

    private func beginConfirmation(_ type: ActionType) -> UUID {
        let confirmation = Confirmation(actionType: type, state: .sending)
        withAnimation(Motion.bannerIn) { self.confirmation = confirmation }
        return confirmation.id
    }

    /// `nil` outcome: nothing was sent (signing failed), so just clear it.
    private func finishConfirmation(_ id: UUID, outcome: BroadcastTally.Outcome?) {
        guard confirmation?.id == id else { return }
        guard let outcome else {
            withAnimation(Motion.bannerOut) { confirmation = nil }
            return
        }
        withAnimation(Motion.fade) {
            confirmation?.state = outcome == .accepted ? .confirmed : .unconfirmed
        }
        let delay: TimeInterval = outcome == .accepted ? 2.5 : 4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self?.confirmation?.id == id else { return }
            withAnimation(Motion.bannerOut) { self?.confirmation = nil }
        }
    }

    /// Makes room for a new action. One still counting down is sent now, not
    /// dropped (`PendingActionFlush`).
    private func clearPrevious() {
        let flush = pendingCompletion
        let decision = PendingActionFlush.decide(
            hasPending: countdown != nil && flush != nil,
            queuedAccount: pendingQueuedAccount,
            activeAccount: ConfigService.shared.activeAccountHexPubkey
        )
        countdown?.cancel()
        countdown = nil
        pendingCompletion = nil
        endBackgroundTaskIfNeeded()
        if decision == .sendNow, let flush {
            // Its note stays in the feed: it is being sent.
            Task { @MainActor in await flush() }
        } else if let event = pendingEvent {
            Self.withdraw(event.id)
        }
        if decision == .drop {
            // Beside the new action's pill, which takes the place of this one's.
            ErrorNotificationManager.shared.show(
                PendingActionFlush.notSentLabel(.switchedAccounts, draftKept: pendingDraftId != nil),
                icon: "clock", style: .warning)
        }
        pendingEvent = nil
        pendingDraftId = nil
        isShowing = false
        bannerNoteId = nil
        actionType = nil
    }

    /// Starts the pill for a new action and returns its delay. With the delay
    /// Off the pill never appears; the action runs as soon as it is queued.
    private func showBanner() -> Double {
        let duration = ActionType.countdownDuration
        totalTime = duration
        timeRemaining = duration
        if duration > 0 {
            withAnimation(Motion.bannerIn) { isShowing = true }
        }
        return duration
    }

    private func beginCountdown(duration: Double, onComplete: @escaping @MainActor () async -> Void) {
        // Covers the countdown + mine/sign + broadcast that follows it, so the
        // OS doesn't suspend/kill the app mid-post if the user backgrounds it
        // (e.g. locks the phone) right after tapping post — PoW mining can
        // make this window last several seconds.
        beginBackgroundTask()
        let endTime = Date().addingTimeInterval(duration)
        // The account the action was queued under. The switch listener in
        // init hops the main queue after the switch itself, so a countdown
        // that ends in that gap would still sign as the new account; checking
        // the active account here, at the moment it goes out, closes the gap.
        let queuedAccount = ConfigService.shared.activeAccountHexPubkey
        pendingCompletion = onComplete
        pendingQueuedAccount = queuedAccount
        countdown = Task { @MainActor in
            while Date() < endTime {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled {
                    self.endBackgroundTaskIfNeeded()
                    return
                }
                self.timeRemaining = max(0, endTime.timeIntervalSinceNow)
            }
            if Task.isCancelled {
                self.endBackgroundTaskIfNeeded()
                return
            }
            guard ConfigService.shared.activeAccountHexPubkey == queuedAccount else {
                self.cancelForAccountSwitch()
                return
            }
            // Committed: a new action must not run it a second time.
            self.pendingCompletion = nil
            withAnimation(Motion.bannerOut) {
                self.isShowing = false
                self.actionType = nil
            }
            self.bannerNoteId = nil
            await onComplete()
            self.endBackgroundTaskIfNeeded()
        }
    }

    #if os(iOS)
    /// Ended by iOS's expiration handler too, so an overstayed broadcast
    /// gives the time back instead of getting the app killed.
    private var backgroundTime: BackgroundUploadTime?

    private func beginBackgroundTask() {
        endBackgroundTaskIfNeeded()
        backgroundTime = BackgroundUploadTime(name: "PendingPostBroadcast")
    }

    private func endBackgroundTaskIfNeeded() {
        backgroundTime?.end()
        backgroundTime = nil
    }
    #else
    private func beginBackgroundTask() {}
    private func endBackgroundTaskIfNeeded() {}
    #endif
}
