import SwiftUI

// MARK: - FeedPrefetcher

/// Starts the network work for feed rows before they are on screen. Every row
/// otherwise begins fetching in its own `onAppear`, so each one visibly
/// assembled itself as it scrolled in.
@MainActor
enum FeedPrefetcher {
    /// Rows to warm below the one that just appeared.
    static let lookahead = 8

    /// Matches `FeedPhotoView`'s full-size ask, so a warmed photo is the
    /// same pixel-store entry the row will ask for.
    private static let photoMaxDimension: CGFloat = 800

    /// Most quotes and media URLs warmed per note: a spam or gallery note
    /// with hundreds started a task and a socket for each (crash review R3).
    static let maxPerNote = 10

    private static var warmedNoteIds = Set<String>()

    static func warm<S: Sequence>(_ notes: S, feedService: FeedService, nostrService: NostrService) where S.Element == FeedNote {
        if warmedNoteIds.count > 5000 { warmedNoteIds.removeAll() }

        var missingProfiles: [String] = []
        for note in notes where warmedNoteIds.insert(note.id).inserted {
            if let pictureURL = nostrService.profiles[note.pubkey]?.pictureURL {
                AvatarImageCache.shared.load(url: pictureURL) { _ in }
            } else if nostrService.profiles[note.pubkey] == nil {
                missingProfiles.append(note.pubkey)
            }

            if note.isReply, let parentId = note.parentEventId {
                feedService.fetchMissingNote(id: parentId)
            }
            if note.kind == 6, note.content.isEmpty, let refId = note.repostedEventId {
                feedService.fetchMissingNote(id: refId)
            }
            for quoteId in note.quotedEventIds.prefix(maxPerNote) {
                feedService.fetchMissingNote(id: quoteId)
            }

            // Low data (and light media) warms nothing: no bytes for rows
            // the user may never see (MediaPolicy, plan E4).
            if !LightMediaMode.shared.isOn {
                for url in note.mediaURLs.prefix(maxPerNote) {
                    warmMedia(url)
                }
            }
        }
        if !missingProfiles.isEmpty {
            nostrService.fetchMissingProfiles(for: missingProfiles)
        }
    }

    /// Photos are downloaded and decoded into the memory cache; GIFs only to
    /// disk. Videos are left alone: prefetching them costs whole files for rows
    /// the user may never see. A URL whose type is not known yet (no extension,
    /// no imeta `m`, never sniffed) is resolved first with the same HEAD the row
    /// itself would make, so a carousel of extensionless blossom photos is
    /// warmed too instead of every page loading as it is swiped to.
    private static func warmMedia(_ url: URL) {
        guard let kind = MediaKindResolver.cachedKind(for: url) else {
            Task(priority: .utility) {
                let kind = await MediaKindResolver.kind(for: url)
                guard kind == .image || kind == .gif else { return }
                await MainActor.run { warmMedia(url, kind: kind) }
            }
            return
        }
        warmMedia(url, kind: kind)
    }

    private static func warmMedia(_ url: URL, kind: MediaKind) {
        switch kind {
        case .image:
            guard MediaCacheService.shared.cachedImage(for: url) == nil else { return }
            // The same engine ask the row makes, so the row finds this copy.
            let request = MediaEngine.Request(url: url, purpose: .feed, points: Double(photoMaxDimension), background: true)
            guard MediaEngine.shared.memoryImage(request, lowData: false) == nil else { return }
            Task(priority: .utility) {
                _ = try? await MediaEngine.shared.image(request, lowData: false)
            }
        case .gif:
            Task(priority: .utility) {
                _ = await MediaCacheService.shared.fetchData(url: url, priority: .low)
            }
        default:
            return
        }
    }
}
