import SwiftUI

extension View {
    /// Holds a sheet against a swipe down while `holds` is true, and runs
    /// `ask` when someone tries, so the screen can offer to discard instead of
    /// doing nothing. Put it on the sheet's own content. On the Mac a sheet
    /// can't be swiped away, so there it does nothing.
    @ViewBuilder
    func asksBeforeSwipe(_ holds: Bool, ask: @escaping () -> Void) -> some View {
        #if os(iOS)
        interactiveDismissDisabled(holds)
            .background(SwipeAttemptReader(ask: ask).frame(width: 0, height: 0).accessibilityHidden(true))
        #else
        self
        #endif
    }
}

#if os(iOS)
/// SwiftUI holds the sheet but never says a swipe was tried; UIKit tells the
/// sheet's delegate. This stands in front of SwiftUI's own delegate, passes
/// everything on to it, and listens for that one call.
private struct SwipeAttemptReader: UIViewControllerRepresentable {
    let ask: () -> Void

    func makeUIViewController(context: Context) -> Reader { Reader() }
    func updateUIViewController(_ reader: Reader, context: Context) { reader.listener.ask = ask }
    static func dismantleUIViewController(_ reader: Reader, coordinator: ()) { reader.detach() }

    final class Reader: UIViewController {
        let listener = Listener()
        private weak var sheet: UIPresentationController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard sheet == nil else { return }
            var top: UIViewController = self
            while let parent = top.parent { top = parent }
            guard top.presentingViewController != nil, let sheet = top.presentationController else { return }
            self.sheet = sheet
            listener.original = sheet.delegate
            sheet.delegate = listener
        }

        func detach() {
            if let sheet, sheet.delegate === listener { sheet.delegate = listener.original }
        }
    }

    final class Listener: NSObject, UIAdaptivePresentationControllerDelegate {
        var ask: () -> Void = {}
        weak var original: UIAdaptivePresentationControllerDelegate?

        func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
            original?.presentationControllerDidAttemptToDismiss?(controller)
            ask()
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
    }
}
#endif
