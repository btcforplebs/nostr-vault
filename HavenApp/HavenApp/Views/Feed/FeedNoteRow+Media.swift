import SwiftUI

extension FeedNoteRow {
    // MARK: - Media Grid Helper

    /// Renders media URLs using FeedMediaView in a swipeable carousel.
    @ViewBuilder
    func feedMediaCarousel(urls: [URL]) -> some View {
        if urls.isEmpty {
            EmptyView()
        } else if urls.count == 1 {
            // Single media — full width, proper aspect ratio
            FeedMediaView(
                url: urls[0],
                onTap: { onMedia?(urls[0], urls) },
                maxHeight: 400,
                isThumbnail: false
            )
            .meshMediaNote(author: bodySource.pubkey, tags: bodySource.tags)
            .frame(maxWidth: .infinity)
        } else if showsAllMedia {
            // The composer's preview: the row takes no taps there, so a
            // carousel showed only its first page (Logen 12-10). Every photo
            // laid out at once, numbered in the order it will post.
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                // Keyed by the photo, not its slot: FeedMediaView loads once
                // on appear, so slot-keyed tiles kept their old picture when
                // the composer strip was reordered under an open preview.
                ForEach(Array(Self.previewGridItems(urls).enumerated()), id: \.element.id) { offset, item in
                    let url = item.url
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            FeedMediaView(url: url, isThumbnail: true)
                                .meshMediaNote(author: bodySource.pubkey, tags: bodySource.tags)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            Text("\(offset + 1)")
                                .font(.appSystem(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.black.opacity(0.7)))
                                .padding(6)
                        }
                        .accessibilityLabel("Image \(offset + 1) of \(urls.count)")
                }
            }
        } else {
            // Multiple media — swipeable carousel. No fade on the pages: a page
            // swiped to fading in from clear showed the grey placeholder first.
            MediaPagerView(items: urls) { url in
                FeedMediaView(
                    url: url,
                    onTap: { onMedia?(url, urls) },
                    maxHeight: 400,
                    isThumbnail: false,
                    fillsFrame: true
                )
                .meshMediaNote(author: bodySource.pubkey, tags: bodySource.tags)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            // Every page fills the whole carousel (fillsFrame) rather than
            // sitting letterboxed in it.
            .frame(height: 400)
        }
    }

    /// One preview tile: the URL plus which copy of it this is, so the same
    /// URL attached twice still gets two distinct, stable identities.
    struct PreviewGridItem: Identifiable {
        let id: String
        let url: URL
    }

    static func previewGridItems(_ urls: [URL]) -> [PreviewGridItem] {
        var seen: [URL: Int] = [:]
        return urls.map { url in
            let copy = seen[url, default: 0]
            seen[url] = copy + 1
            return PreviewGridItem(id: "\(copy)|\(url.absoluteString)", url: url)
        }
    }

    /// Arms the terminal failure state for the parent-note skeleton: if the
    /// parent still hasn't arrived 12s after a fetch was requested, the
    /// skeleton is replaced with "Could not load original note" and a Retry
    /// action, instead of breathing forever.
    ///
    /// Deliberately does not re-check `rowData.parentNote` before setting the
    /// flag: `rowData` is a `let`, so this escaping closure would only ever
    /// see the value captured 12 seconds ago, never an arrival in between.
    /// Safe because the view always checks `if let parent = rowData.parentNote`
    /// before `else if parentFetchFailed` — a parent that loaded in the
    /// meantime renders regardless of this flag. Do not reorder those branches
    /// without giving this timeout a live way to observe the current note.
    /// A parent or quoted note replacing its skeleton: the swap itself is
    /// instant (a removal transition would keep the skeleton in the stack
    /// while the note fades in, briefly doubling the height), and only the
    /// arriving note fades.
    static var arrivalTransition: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Motion.media), removal: .identity)
    }

    /// Same budget as the parent fetch; collapses a quote that never arrives
    /// to one line instead of shimmering forever.
    func scheduleQuoteFetchTimeout(_ id: String) {
        guard !quoteFetchStarted.contains(id) else { return }
        quoteFetchStarted.insert(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            quoteFetchFailed.insert(id)
        }
    }

    func scheduleParentFetchTimeout(_ id: String) {
        guard parentFetchStartedAt == nil else { return }
        parentFetchStartedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            parentFetchFailed = true
        }
    }
}
