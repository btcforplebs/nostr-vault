import Foundation

/// The app's side of `NotificationReadiness`: holds an alert back until its
/// note, and its author's name and picture, can draw.
extension LocalNotificationService {
    /// Waits, bounded, until the note behind a `type` alert and its author can
    /// show on screen. Returns the note lookup (`carriedNotes`), retried while
    /// the relay has not answered with the event, so the alert carries it.
    /// The note and the author are waited for side by side, within
    /// `NotificationReadiness.cap` (RT-3); the note gets its full wait under
    /// `hidesNotes` mute rules.
    static func awaitRenderable(type: String, id: String, author: String, hidesNotes: Bool = false,
                                carried initial: [String: String] = [:]) async -> [String: String] {
        let needs = NotificationReadiness.needs(type: type)
        if needs.profile { requestProfile(author) }
        let (carried, _) = await NotificationReadiness.together({ @MainActor in
            var carried = initial
            if needs.note, carried[NotificationNote.eventKey] == nil {
                _ = await NotificationReadiness.wait(timeout: NotificationReadiness.noteWait(hidesNotes: hidesNotes)) {
                    carried = await carriedNotes(type: type, id: id)
                    return carried[NotificationNote.eventKey] != nil
                }
            }
            return carried
        }, { @MainActor in
            if needs.profile { await awaitAuthor(author, avatar: needs.avatar, within: NotificationReadiness.cap) }
        })
        return carried
    }

    /// Waits for `pubkey`'s profile and, when `avatar`, its picture in the
    /// avatar cache, so the list, pill and badge name a person the app can draw.
    /// `within`: the profile and picture together get at most this long
    /// (a note alert, RT-3); nil keeps the separate profile and picture waits.
    static func awaitAuthor(_ pubkey: String, avatar: Bool = true, within: TimeInterval? = nil) async {
        guard NotificationPolicy.isPubkeyHex(pubkey) else { return }
        let nostr = NostrService.shared
        let start = Date()
        requestProfile(pubkey)
        let hasProfile = await NotificationReadiness.wait(timeout: within ?? NotificationReadiness.profileTimeout) {
            nostr.profiles[pubkey] != nil
        }
        guard hasProfile, avatar, let url = nostr.profiles[pubkey]?.pictureURL else { return }
        let left = within.map { max(0, $0 - Date().timeIntervalSince(start)) } ?? NotificationReadiness.avatarTimeout
        await warmAvatar(url, timeout: left)
    }

    private static func requestProfile(_ pubkey: String) {
        guard NotificationPolicy.isPubkeyHex(pubkey),
              NostrService.shared.profiles[pubkey] == nil else { return }
        NostrService.shared.fetchMissingProfiles(for: [pubkey])
    }

    /// Loads the picture into the cache the avatar views read, giving up after
    /// `NotificationReadiness.avatarTimeout`.
    private static func warmAvatar(_ url: URL, timeout: TimeInterval = NotificationReadiness.avatarTimeout) async {
        if AvatarImageCache.shared.image(for: url) != nil { return }
        AvatarImageCache.shared.load(url: url) { _ in }
        _ = await NotificationReadiness.wait(timeout: timeout) {
            AvatarImageCache.shared.image(for: url) != nil || MediaCacheService.shared.isKnown404(url: url)
        }
    }
}
