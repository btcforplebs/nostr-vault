import SwiftUI

/// Save for later (kind 10003): a shared link goes on the account's Bookmarks
/// list, publicly or privately. Written through the Bookmarks store's own
/// merged-list path (`NostrService.publishMergedList`, as
/// `NostrService.publishBookmark`), never a list of its own: the newest list
/// the account's relays agree on is fetched at the tap, only this one `r` tag
/// is added, and a private part this device can't open is never written
/// over. Private entries are encrypted to the account itself: NIP-44, or
/// NIP-04 when the list's private part already is (as the mute list path). Tron
/// review (private bookmarks). Twin: BookmarkShareHandler.kt.
struct BookmarkShareHandler: SharePortalHandler {
    let action = NVShareAction.bookmark

    func review(_ intent: NVShareIntent, close: @escaping () -> Void) -> AnyView {
        AnyView(BookmarkShareReviewView(intent: intent, close: close))
    }
}

extension BookmarkShareHandler {
    enum Outcome: Equatable {
        case saved(privately: Bool)
        case alreadyPublic
        case alreadyPrivate
        /// Not signed or not sent; `why` is said on the card.
        case failed(String)
    }

    /// The link the share saves, if it named one.
    static func url(for intent: NVShareIntent) -> String? {
        BookmarkShareTags.url(NVShareClassifier.webURL(of: NVShareInput(url: intent.source.url, text: intent.source.text)))
    }

    /// Adds `url` to the active account's bookmarks. The card only offers
    /// this for the account the share was meant for, once it is the active one.
    @MainActor
    static func save(_ url: String, privately: Bool) async -> Outcome {
        guard ConfigService.shared.activeAccountCanSign else { return .failed("This account is read-only here.") }
        let hex = ConfigService.shared.activeAccountHexPubkey
        let config = ConfigService.shared.config
        let npub = config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
        guard !hex.isEmpty else { return .failed("No account is signed in.") }

        var result: Outcome?
        let event = await NostrService.shared.publishMergedList(kind: BookmarkShareTags.kind, author: hex, signAsNpub: npub,
                                                                skipIfUnchanged: true) { published in
            let tags = published?.tags ?? []
            let content = published?.content ?? ""
            let saved = await BookmarkShareTags.saving(
                url, tags: tags, content: content, privately: privately,
                decrypt: { try await MuteListStore.decryptToSelf($0, me: hex, nip04: $1) },
                encrypt: { try await MuteListStore.encryptToSelf($0, me: hex, nip04: $1) })
            switch saved {
            case .list(let next, let sealed): return (next, sealed)
            case .alreadyPublic: result = .alreadyPublic
            case .alreadyPrivate: result = .alreadyPrivate
            case .cannotOpen: result = .failed("Your private bookmarks couldn't be opened here, so nothing was changed.")
            case .cannotSeal: result = .failed("Your signer couldn't encrypt the private bookmark, so nothing was changed.")
            }
            return (tags, content)
        }
        if let result { return result }
        guard let event, event.pubkey == hex, event.kind == BookmarkShareTags.kind else {
            return .failed("Not saved: your relays didn't answer, or your signer didn't sign.")
        }
        // The Bookmarks page and the note menus read the new list.
        await BookmarkService.shared.refresh(force: true)
        return .saved(privately: privately)
    }
}
