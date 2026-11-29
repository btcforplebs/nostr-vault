import SwiftUI

// Carded / Uncarded (`PostStyle`): the pieces every post list shares.
//
// A post's own card (FeedNoteRow, the Vault's NoteRow, a threaded feed card,
// the thread page's opened note) checks `isCarded` and draws its card only in
// Carded. Each list then puts `.postListRow(inset:gap:)` on its rows:
//
// - Carded: the row gets the list's side inset, and the list's own spacing is
//   the gap between cards — exactly the look the app had.
// - Uncarded: no side inset (edge to edge), the row grows half the gap into
//   each neighbour so the posts touch, and a glowing accent line sits on the
//   seam where the gap was.
//
// Growing into the gap (negative padding) keeps every list's own spacing
// untouched, so loaders, headers and empty states in the same stack keep
// their room in both styles.

extension View {
    /// One post in a list. `inset` is the side margin the list gives cards,
    /// `gap` the spacing between rows of its stack.
    func postListRow(inset: CGFloat = 16, gap: CGFloat = 12) -> some View {
        modifier(PostListRow(inset: inset, gap: gap))
    }
}

struct PostListRow: ViewModifier {
    let inset: CGFloat
    let gap: CGFloat
    @AppStorage(PostStyle.storageKey) private var setting = PostStyle.carded.rawValue

    func body(content: Content) -> some View {
        if PostStyle(setting: setting).isCarded {
            content.padding(.horizontal, inset)
        } else {
            content
                .postSeam()
                .padding(.vertical, -gap / 2)
        }
    }
}

extension View {
    /// Uncarded only: the seam line on this post's bottom edge, for stacks
    /// that already set their spacing from the style themselves (the thread
    /// page). Carded: nothing.
    func postSeam() -> some View {
        modifier(PostSeam())
    }
}

struct PostSeam: ViewModifier {
    @AppStorage(PostStyle.storageKey) private var setting = PostStyle.carded.rawValue

    func body(content: Content) -> some View {
        if PostStyle(setting: setting).isCarded {
            content
        } else {
            content.overlay(alignment: .bottom) {
                PostSeamLine()
                    // Centre the line on the row's bottom edge, the seam.
                    .alignmentGuide(.bottom) { $0[VerticalAlignment.center] }
            }
        }
    }
}

/// The thin glowing accent line between two Uncarded posts. A soft gradient
/// band rather than a shadow: a shadow is an offscreen pass per row on every
/// scroll frame, the gradient is a plain fill.
struct PostSeamLine: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.havenPurple.opacity(0), Color.havenPurple.opacity(0.28), Color.havenPurple.opacity(0)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 9)
            Rectangle()
                .fill(Color.havenPurple.opacity(0.9))
                .frame(height: 1)
        }
        .frame(height: 9)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A post's surface in Uncarded: no card, the same inner padding, and a faint
/// accent wash when it is the note you are reading, so it still stands out.
struct UncardedPostSurface: ViewModifier {
    var padding: CGFloat = 14
    var isFocused = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(isFocused ? Color.havenPurple.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
    }
}

extension View {
    func uncardedPostSurface(padding: CGFloat = 14, isFocused: Bool = false) -> some View {
        modifier(UncardedPostSurface(padding: padding, isFocused: isFocused))
    }
}
