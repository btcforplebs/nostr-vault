import SwiftUI

/// "2 photos or videos" in the drafts list, for those that show nowhere in the
/// draft's text because they have no link yet.
struct DraftPhotosLine: View {
    let draftId: String

    var body: some View {
        let count = DraftPhotoStore.shared.photos(draftId: draftId).count
        if count > 0 {
            Label(count == 1 ? "1 photo or video" : "\(count) photos or videos", systemImage: "photo")
                .font(.appCaption)
                .foregroundColor(.secondary)
        }
    }
}
