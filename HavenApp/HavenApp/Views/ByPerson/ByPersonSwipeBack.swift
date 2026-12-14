import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Swipe back from a person's notes to the people list (Logen 2026-12-14):
/// a pan from the left screen edge slides the page with the finger, like a
/// pushed page's. Let go past a third of the width, or flick right, and it
/// goes Back (`ByPersonSwipeRule`); otherwise it springs back.
///
/// The person page is swapped in place inside the feed's scroll view, not
/// pushed, so the system's own swipe back has nothing to pop. The edge pan
/// is a UIKit recognizer: a SwiftUI drag on scroll content stops scrolling
/// and taps (SwipeToReply). iOS 18+; elsewhere the People button.
struct ByPersonSwipeBack: ViewModifier {
    let onBack: () -> Void

    /// How far right the page sits now.
    @State private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content
                .offset(x: offset)
                .opacity(offset > 0 ? 0.92 : 1)
                .gesture(LeftEdgePan(slid: { offset = max(0, $0) }, ended: finish))
        } else {
            content
        }
        #else
        content
        #endif
    }

    private func finish(dx: CGFloat, velocity: CGFloat, width: CGFloat) {
        guard ByPersonSwipeRule.goesBack(dx: dx, velocity: velocity, width: width) else {
            withAnimation(Motion.snapBack) { offset = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.16)) {
            offset = width
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                offset = 0
                onBack()
            }
        }
    }
}

#if os(iOS)
/// A pan that starts only at the left edge of the screen.
@available(iOS 18.0, *)
private struct LeftEdgePan: UIGestureRecognizerRepresentable {
    /// Rightward travel since the pan began.
    let slid: (CGFloat) -> Void
    /// Travel, speed to the right, and the width the page slides across.
    let ended: (CGFloat, CGFloat, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let pan = UIScreenEdgePanGestureRecognizer()
        pan.edges = .left
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIScreenEdgePanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: slid(dx)
        case .ended:
            let width = pan.view?.window?.bounds.width ?? pan.view?.bounds.width ?? 0
            ended(dx, pan.velocity(in: pan.view).x, width)
        case .cancelled, .failed: ended(0, 0, 0)
        default: break
        }
    }
}
#endif
