import SwiftUI

/// A conversation with several people (DMRoom): two of their pictures,
/// overlapped, in the space one picture takes. Used by the inbox row and the
/// thread header. Android twin: ui/components/DMRoomAvatar.kt.
struct DMRoomAvatar: View {
    let members: [String]
    let profiles: [String: FeedProfile]
    var size: CGFloat = 52
    var load = true

    var body: some View {
        let small = size * 0.68
        ZStack(alignment: .topLeading) {
            ForEach(Array(members.prefix(2).enumerated()), id: \.offset) { index, pubkey in
                AvatarView(url: profiles[pubkey]?.pictureURL, pubkey: pubkey, size: small, load: load)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.platformWindowBackground, lineWidth: index == 0 ? 0 : 2))
                    .offset(x: index == 0 ? 0 : size - small, y: index == 0 ? 0 : size - small)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// "Alice, Bob and Carol", or "Alice, Bob and 3 others", by profile name
    /// (or the start of the pubkey before the profile loads).
    static func title(_ members: [String], profiles: [String: FeedProfile]) -> String {
        let names = members.map { profiles[$0]?.shownName ?? String($0.prefix(8)) + "…" }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2, 3: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        default: return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) others"
        }
    }
}
