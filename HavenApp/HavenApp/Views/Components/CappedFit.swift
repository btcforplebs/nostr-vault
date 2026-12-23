import SwiftUI

// MARK: - Capped fit

extension View {
    /// Sizes a picture to `ratio`, as wide as offered but no taller than
    /// `cap`. `.frame(maxHeight:)` alone keeps the offered width, so a tall
    /// photo drew narrow inside a full-width box that took every tap beside
    /// it (measured on a sim, Logen 12-08).
    @ViewBuilder
    func fitUnderCap(ratio: CGFloat?, cap: CGFloat) -> some View {
        if let ratio, ratio > 0, cap.isFinite {
            CappedFitLayout(ratio: ratio, cap: cap) { self }
        } else {
            self
        }
    }
}

private struct CappedFitLayout: Layout {
    let ratio: CGFloat
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // A height offered below the cap caps it too, as the frame did.
        let limit = min(cap, proposal.height.map { $0.isFinite ? $0 : cap } ?? cap)
        var width = proposal.width ?? limit * ratio
        if !width.isFinite { width = limit * ratio }
        var height = width / ratio
        if height > limit { height = limit; width = limit * ratio }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            view.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
        }
    }
}
