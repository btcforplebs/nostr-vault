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
    func handleCancelTapped() {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSavableContent = !trimmed.isEmpty && (trimmed.contains(" ") || trimmed.count > 10)
        if hasSavableContent {
            showingDiscardConfirm = true
        } else {
            note.cancelled = true
            // Closed with nothing kept as a draft: take back what went up.
            withdrawHostedUploads()
            performDismiss()
        }
    }

    /// Save Draft keeps the text and the links in it. A photo still going up
    /// has no link there, so it would be public with nothing pointing to it.
    func saveDraftAndDismiss() {
        note.cancelled = true
        for attachment in note.attachments where !attachment.upload.isFinished { withdraw(attachment.id) }
        performDismiss()
    }

    func discardDraftAndDismiss() {
        note.cancelled = true
        autoSaveTask?.cancel()
        withdrawHostedUploads()
        if let id = draftId {
            Task { await DraftService.shared.deleteDraft(id: id) }
        }
        // Nothing left to persist — mark current content "saved" so if performDismiss
        // were ever reached again it wouldn't re-save.
        lastSavedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    func performDismiss() {
        autoSaveTask?.cancel()

        // The one relay save of this composer session (it signs the draft),
        // only if the content changed since the relay copy
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty
            && (trimmed.contains(" ") || trimmed.count > 10)
            && trimmed != lastSavedContent {
            let id = draftId ?? UUID().uuidString
            if draftId == nil { draftId = id }

            // Fire off save — local disk write happens immediately inside saveDraft,
            // relay sync is best-effort and queued if unavailable
            Task {
                await DraftService.shared.saveDraft(
                    draftId: id,
                    content: convertMentionsToNostr(content),
                    replyTo: effectiveReplyTo,
                    quoteTo: effectiveQuoteTo,
                    taggedPubkeys: taggedPubkeys,
                    targetRelays: effectiveTargetRelays,
                    authorPubkey: draftAuthorHex
                )
            }
        }

        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    // MARK: - Draft Auto-Save

    func scheduleAutoSave(_ text: String) {
        autoSaveTask?.cancel()

        // Don't schedule saves while a post is in progress
        guard !isPosting else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Don't save empty content or very short fragments
        guard !trimmed.isEmpty, trimmed.contains(" ") || trimmed.count > 10 else { return }
        // Don't save if nothing changed since the last relay copy
        guard trimmed != lastSavedContent else { return }

        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000) // 1.5s debounce
            guard !Task.isCancelled else { return }
            // Re-check after waking — a post may have started during the debounce
            guard !isPosting else { return }

            let id = draftId ?? UUID().uuidString
            if draftId == nil {
                await MainActor.run { draftId = id }
            }

            // Device copy only. Signing the relay copy here asked a remote
            // signer on every typing pause (about ten signs per note); it is
            // signed once, when the composer closes (performDismiss), so
            // `lastSavedContent` (what the relay has) is left alone.
            await MainActor.run {
                DraftService.shared.saveDraftLocally(
                    draftId: id,
                    content: convertMentionsToNostr(content),
                    replyTo: effectiveReplyTo,
                    quoteTo: effectiveQuoteTo,
                    taggedPubkeys: taggedPubkeys,
                    targetRelays: effectiveTargetRelays,
                    authorPubkey: draftAuthorHex,
                    durable: false
                )
            }
        }
    }

    func loadDraft(_ draft: Draft) {
        draftId = draft.id
        draftLoaded = true
        draftTargetRelays = draft.targetRelays
        content = convertNostrToMentions(draft.content)
        lastSavedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)

        // Restore reply context from saved draft
        // A reply draft stays a reply: the stand-in from its saved tags keeps
        // the "Reply" title and the root/reply tags until the real note loads
        // (or for good, when no relay has it), so it never posts as a new note.
        if let replyId = draft.replyToId {
            if let found = FeedService.shared.findNote(id: replyId) {
                draftReplyTo = found
            } else {
                draftReplyTo = draft.standInParent
                let draftId = draft.id
                Task { @MainActor in
                    guard let note = await DraftParentLoader.load(replyId),
                          self.draftId == draftId, self.draftReplyTo?.id == replyId else { return }
                    self.draftReplyTo = note
                }
            }
        } else {
            draftReplyTo = nil
        }

        // Restore quote context from saved draft
        // A quote of a repost saves the original's id, which may only exist
        // inside the repost that carried it — find that repost and rebuild the
        // original from it. Older drafts that saved the wrapper id resolve
        // through quoteTarget too, so they come back citing the original.
        if let quoteId = draft.quoteId {
            let feed = FeedService.shared
            let found = feed.findNote(id: quoteId)
                ?? feed.notes.first(where: { $0.id == quoteId })
                ?? feed.notes.first(where: { $0.kind == 6 && $0.repostedEventId == quoteId })
            if let found {
                draftQuoteTo = feed.quoteTarget(for: found)
            } else {
                // Not in feed memory (e.g. after a restart): keep the quote
                // with a stand-in from the saved q tag, so the next autosave
                // doesn't drop it, then swap in the real note once it loads.
                draftQuoteTo = draft.standInQuote
                let draftId = draft.id
                Task { @MainActor in
                    guard let note = await DraftParentLoader.load(quoteId),
                          self.draftId == draftId, self.draftQuoteTo?.id == quoteId else { return }
                    self.draftQuoteTo = feed.quoteTarget(for: note)
                }
            }
        } else {
            draftQuoteTo = nil
        }
    }
}

extension ComposeView {
    /// The account this composer writes as (hex). A switch while typing
    /// moves the draft with it to the new account.
    var draftAuthorHex: String? {
        guard let npub = postAsPicked, let hex = Bech32.decode(npub)?.hexString, !hex.isEmpty else { return nil }
        return hex
    }
}
