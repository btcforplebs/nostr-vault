import SwiftUI

/// A link's card inside a note: a boost note's episode page becomes a Play
/// row (`BoostPlayCard`); every other link keeps its web card.
struct NoteLinkCard: View {
    let url: URL
    let boost: BoostNote?

    var body: some View {
        if let boost, boost.owns(url) {
            BoostPlayCard(boost: boost, url: url)
        } else {
            LinkPreviewCard(url: url)
        }
    }
}

/// The Play row under a boost note whose text has no link card for it
/// (Boost Me Bitch writes its page without "https://"; some apps write no
/// link at all). Nothing for other notes.
struct BoostPlayTail: View {
    let boost: BoostNote?
    let links: [URL]

    var body: some View {
        if let boost, !links.contains(where: boost.owns) {
            BoostPlayCard(boost: boost, url: nil)
        }
    }
}
