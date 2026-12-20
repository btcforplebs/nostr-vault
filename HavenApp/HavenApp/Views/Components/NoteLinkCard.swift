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
