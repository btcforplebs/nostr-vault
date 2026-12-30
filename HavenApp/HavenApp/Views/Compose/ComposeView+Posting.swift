import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CryptoKit
import AVFoundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

extension ComposeView {
    private static let accountChangedMessage = "The account changed while this note was posting, so it was not sent. Your note is saved as a draft."

    func postNote() {
        // The account changed since this reply was opened (a notification
        // tap, the switcher): switch back rather than sign with the wrong key,
        // and let Post be tapped again once that account is active.
        if let npub = PostingAccount.switchTarget(postAs: postAsPicked,
                                                  active: configService.config.activeAccountNpub,
                                                  owner: configService.config.ownerNpub) {
            configService.switchActiveAccount(to: npub)
            let hex = Bech32.decode(npub)?.hexString ?? ""
            let name = nostrService.profiles[hex]?.bestName ?? AccountSwitcherIdentity.shortNpub(npub)
            let message = "This reply is for \(name). Switched back to \(name); tap Post again."
            ErrorNotificationManager.shared.show(message)
            error = message
            return
        }
        // A working nsec in the text: nothing is saved, uploaded or signed,
        // and the text stays to be fixed.
        if SecretKeyLeak.containsSecretKey(content) {
            error = SecretKeyLeak.blockMessage
            return
        }
        tilePlayback.stop()
        isPosting = true
        autoSaveTask?.cancel()
        autoSaveTask = nil

        // The account this note is for, locked now: the signer reads whichever
        // account is active when it signs, after the media upload, and the
        // account can change in between (see PostingAccount).
        let lockedRawNpub = configService.config.activeAccountNpub
        let lockedNpub = PostingAccount.resolve(active: lockedRawNpub, owner: configService.config.ownerNpub)
        let lockedHex = configService.activeAccountHexPubkey

        // Durably persist the current text to disk BEFORE the (potentially long) post
        // begins, so an unexpected crash during upload/mining/broadcast can't lose it.
        // The draft is cleared only once the post actually broadcasts (PendingPostManager),
        // so a cancel or crash in the pending window leaves it recoverable.
        let trimmedForDraft = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedForDraft.isEmpty || !attachments.isEmpty {
            keepDraft(durable: true, author: lockedHex)
        }

        Task {
            // Request background execution time so upload + PoW mining (which can take
            // several seconds, more on slower devices or with PoW set high) isn't killed
            // mid-flight if the user backgrounds the app or locks the phone right after
            // tapping post.
            // Handed back when iOS says the time is up, not only at the end.
            #if os(iOS)
            let backgroundTime = BackgroundUploadTime(name: "ComposePost")
            defer { backgroundTime.end() }
            #endif

            // 1. Media. Each attachment began uploading when it was picked;
            // wait only for the ones still going (ComposeView+Uploads), after
            // any photo still being read (from iCloud, say) has joined them.
            if note.picks.open > 0 {
                isUploading = true
                guard await note.picks.allArrived() else {
                    // The alert already says which one couldn't be read.
                    isUploading = false
                    isPosting = false
                    return
                }
            }
            if attachments.contains(where: { $0.upload != .hosted }) { isUploading = true }
            let uploadFailure = await finishUploadsForPost(lockedHex: lockedHex)
            isUploading = false
            guard !note.cancelled else {
                isPosting = false
                return
            }
            if let uploadFailure {
                error = uploadFailure
                isPosting = false
                return
            }
            // The picked videos stay on disk until the composer closes: after a
            // failed signing, a post from another account uploads them again.

            // The text with mentions as `nostr:` references and each hosted
            // link where the author put it; links never placed go at the end.
            var finalContent = publishedText()
            let baseContent = convertMentionsToNostr(content)

            // NIP-92 descriptors, in content order. Published as `imeta` tags
            // so a reader can reserve the right box before the bytes arrive
            // and can read out what the media is.
            let mediaDescriptors = mediaDescriptors(in: finalContent)

            // Media saved on this device only: the post waits in
            // MediaPostQueue, which lays it out as it always has (text, then
            // each attachment's link in the order picked), so the placed
            // links come out of the body it keeps.
            var queuedMedia: [QueuedMediaPost.Media] = []
            var queueBody = baseContent
            let unreachableServers = note.unreachableServers
            if attachments.contains(where: { $0.upload == .savedOnDevice }) {
                // Post order (the strip), so a reordered note queues in the
                // order the author set.
                for attachment in note.postOrder {
                    let d = attachment.descriptor
                    let hostedURL = attachment.upload == .hosted ? attachment.url?.absoluteString : nil
                    if let hostedURL { queueBody = ComposerPlacement.remove(hostedURL, from: queueBody) }
                    queuedMedia.append(QueuedMediaPost.Media(
                        sha256: d.sha256, mimeType: d.mimeType, url: hostedURL,
                        pixelWidth: d.pixelWidth, pixelHeight: d.pixelHeight,
                        alt: d.alt, byteCount: d.byteCount
                    ))
                }
            }

            // 2. Build Event
            let relayHint = ConfigService.shared.config.replyRelayHint
            let reply = replyTagsAndKind(relayHint: relayHint)
            var tags = reply.tags
            let eventKind = reply.kind

            // @mention p-tags
            for mentionedPubkey in taggedPubkeys {
                // Avoid duplicating p-tags already added for reply/quote
                let alreadyTagged = tags.contains { $0.first == "p" && $0.count > 1 && $0[1] == mentionedPubkey }
                if !alreadyTagged {
                    tags.append(["p", mentionedPubkey])
                }
            }

            // Quote post: append nevent reference and q tag (NIP-18)
            var quoteSuffix: String?
            if let quoted = effectiveQuoteTo {
                quoteSuffix = "\nnostr:\(quoted.nevent)"
                finalContent += "\nnostr:\(quoted.nevent)"
                tags.append(["q", quoted.id, configService.config.publicRelayHint, quoted.pubkey])
                if !tags.contains(where: { $0.count >= 2 && $0[0] == "p" && $0[1] == quoted.pubkey }) {
                    tags.append(["p", quoted.pubkey])
                }
            }

            // NIP-18 `q` (and `p` for its author) for each note pasted into the
            // text, bare or with `nostr:`. The Quote button's note is tagged above.
            let quotingText = finalContent
            let pastedQuoteTags = await MainActor.run {
                QuoteReference.noteQuoteTags(in: quotingText, relayHint: configService.config.publicRelayHint) {
                    FeedService.shared.findNote(id: $0)?.pubkey
                }
            }
            for tag in pastedQuoteTags where !tags.contains(where: { $0.count >= 2 && $0[0] == tag[0] && $0[1] == tag[1] }) {
                tags.append(tag)
            }

            // NIP-18 `q` for each live stream the text embeds ("Share as a note").
            for qTag in LiveStreamShare.quoteTags(in: finalContent, relayHint: configService.config.publicRelayHint)
            where !tags.contains(where: { $0.count >= 2 && $0[0] == "q" && $0[1] == qTag[1] }) {
                tags.append(qTag)
            }

            // NIP-18 `q` for each Nostr song the text embeds ("Post about this").
            for qTag in SongShare.quoteTags(in: finalContent, relayHint: configService.config.publicRelayHint)
            where !tags.contains(where: { $0.count >= 2 && $0[0] == "q" && $0[1] == qTag[1] }) {
                tags.append(qTag)
            }

            // NIP-30: an `emoji` tag for each custom emoji the post uses.
            tags.append(contentsOf: await MainActor.run { customEmojiTags(for: baseContent) })

            // Some media is only on this device: hand the post to the queue,
            // which sends it once an outside server takes the media. Everything
            // above is kept; hashtags and imeta are rebuilt from the final URLs
            // by QueuedMediaPost.assembled(), exactly as below.
            if queuedMedia.contains(where: { $0.url == nil }) {
                let powSnap = PowPreferences.snapshot()
                var waiting = QueuedMediaPost(
                    accountNpub: lockedRawNpub,
                    body: queueBody,
                    media: queuedMedia,
                    quoteSuffix: quoteSuffix,
                    baseTags: tags,
                    kind: eventKind,
                    targetRelays: effectiveTargetRelays,
                    powDifficulty: powSnap.noteEnabled ? powSnap.noteDifficulty : 0
                )
                // Every public server just refused or lost a file: that was the
                // first try, and the message says so.
                let servers = PublicMediaLink.publicServers(configService.config.activeBlossomMirrors)
                for sha256 in waiting.pendingMedia.compactMap(\.sha256)
                where waiting.record(BlossomRefusals.shared.justNow(sha256: sha256), from: servers) {
                    waiting.attempts = 1
                    waiting.lastAttempt = Date()
                    break
                }
                let queued = waiting
                let notKept = queued.refusals.map { MediaUploadOutcomeMessage.notKept($0, triesAgain: !queued.needsUser) }
                let macHost = URL(string: configService.config.macRelayHttpsURL)?.host
                let hosts = unreachableServers.compactMap { URL(string: $0)?.host }
                await MainActor.run {
                    // Cancelled while it was put together.
                    guard !note.cancelled else {
                        isPosting = false
                        return
                    }
                    note.handedOff = true
                    MediaPostQueue.shared.enqueue(queued)
                    // The queue now holds the post on disk; a draft too would
                    // offer to post it a second time.
                    if let id = self.draftId {
                        Task { await DraftService.shared.deleteDraft(id: id) }
                    }
                    if let notKept {
                        ErrorNotificationManager.shared.show(notKept, whole: true)
                    } else {
                        ErrorNotificationManager.shared.show(
                            MediaUploadOutcomeMessage.queued(hosts: hosts, macHost: macHost),
                            icon: "clock.arrow.circlepath",
                            style: .warning
                        )
                    }
                    self.lastSavedContent = self.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    isPosting = false
                    performDismiss()
                }
                return
            }

            // NIP-24 `t` tags. Without these a note typed with #bitcoin is
            // invisible to hashtag feeds — including our own Search tab, which
            // builds its trending list from `t` tags. Read from finalContent so
            // a hashtag inside a `nostr:` reference or a media URL is excluded.
            tags.append(contentsOf: NoteTagging.hashtagTags(in: finalContent))

            // NIP-92 `imeta`, one per uploaded attachment, in content order.
            tags.append(contentsOf: NoteTagging.imetaTags(for: mediaDescriptors))

            // For picked relays only: marked, so no Vault of yours sends it on.
            tags.append(contentsOf: PickedOnlyMark.tags(for: effectiveTargetRelays))

            // 3. Mine PoW + Sign — but not as an account switched to during the
            // upload: that would ask the new account's signer to sign this note.
            let accountUnchanged = await MainActor.run {
                PostingAccount.resolve(active: configService.config.activeAccountNpub, owner: configService.config.ownerNpub) == lockedNpub
            }
            guard !note.cancelled else {
                isPosting = false
                return
            }
            guard accountUnchanged else {
                await MainActor.run {
                    ErrorNotificationManager.shared.show(Self.accountChangedMessage)
                    error = Self.accountChangedMessage
                    isPosting = false
                }
                return
            }
            let isReply = effectiveReplyTo != nil
            let powSnap = PowPreferences.snapshot()
            let powDifficulty = powSnap.noteEnabled ? powSnap.noteDifficulty : 0
            print("ComposeView: signing \(isReply ? "reply" : "post") – mode=\(configService.config.activeSigningMode()) nip46connected=\(NIP46Service.shared.isConnected) tags=\(tags.count) pow=\(powDifficulty)")
            guard let event = await nostrService.mineAndSignEventAsync(kind: eventKind, content: finalContent, tags: tags, difficulty: powDifficulty) else {
                await MainActor.run {
                    let signingMode = configService.config.activeSigningMode()
                    print("ComposeView: sign FAILED – signingMode=\(signingMode) activeNpub=\(configService.config.activeAccountNpub.prefix(20)) isReply=\(isReply)")
                    if signingMode == "nip46" {
                        // Why the signer failed, and a second try; the text
                        // and its saved draft stay (SignerPostFailure).
                        error = SignerPostFailure.message(NIP46Service.shared.lastUserActionError?.errorDescription)
                        errorOffersRetry = true
                    } else {
                        let activeNpub = configService.config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isWhitelisted = !activeNpub.isEmpty && activeNpub != configService.config.ownerNpub
                        if isWhitelisted {
                            error = "No private key stored for this account. Add its nsec in Settings to post as this account."
                        } else {
                            error = "Failed to sign event. Do you have your private key set in Settings?"
                        }
                    }
                    isPosting = false
                }
                return
            }

            DispatchQueue.main.async {
                // Cancelled while it was signed.
                guard !note.cancelled else {
                    isPosting = false
                    return
                }
                // Checked here, in the same main-queue turn that hands the note to
                // PendingPostManager (which cancels on any later switch), so no
                // switch can slip in between the check and the hand-off.
                guard PostingAccount.signedAsLocked(
                    lockedNpub: lockedNpub,
                    lockedHex: lockedHex,
                    activeNow: configService.config.activeAccountNpub,
                    owner: configService.config.ownerNpub,
                    eventPubkey: event.pubkey
                ) else {
                    print("ComposeView: account changed while posting – locked=\(lockedNpub.prefix(20)) signed=\(event.pubkey.prefix(8)); not publishing")
                    // The switch may have torn down this sheet; the banner is seen either way.
                    ErrorNotificationManager.shared.show(Self.accountChangedMessage)
                    error = Self.accountChangedMessage
                    isPosting = false
                    return
                }

                // Add to local feed immediately for preview. A Relays-feed
                // post shows there once a picked relay takes it (StrictRelayPost).
                let feedNote = FeedNote(
                    id: event.id,
                    pubkey: event.pubkey,
                    content: event.content,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                    tags: event.tags,
                    kind: event.kind
                )
                if self.effectiveTargetRelays == nil {
                    FeedService.shared.addNote(feedNote)
                    // Your profile too, not only the feed (meshign#33).
                    NotificationCenter.default.post(name: .havenOwnNotePosted, object: feedNote)
                }

                // Hand to PendingPostManager — it will broadcast after countdown and then
                // delete the backing draft. We keep the draft alive until broadcast so a
                // crash/cancel during the pending window stays recoverable.
                note.handedOff = true
                PendingPostManager.shared.startPost(
                    event: event,
                    content: finalContent,
                    replyTo: self.effectiveReplyTo,
                    quoteTo: self.effectiveQuoteTo,
                    nostrService: self.nostrService,
                    draftId: self.draftId,
                    targetRelays: self.effectiveTargetRelays
                )

                // Mark content as "saved" so performDismiss won't re-save the draft
                self.lastSavedContent = self.content.trimmingCharacters(in: .whitespacesAndNewlines)

                isPosting = false
                performDismiss()
            }
        }
    }
}
