import CoreGraphics

/// The keyboard as the page under the dock sees it. Its notices go to the
/// whole app, so one opening in a sheet used to take the dock and the Post
/// button away on the page behind.
struct PageKeyboard: Equatable {
    /// It is up for a text box on the page itself.
    private(set) var isUp = false
    /// How much of the bottom of the screen it covers.
    private(set) var height: CGFloat = 0

    /// - Parameter onPage: the text box is on the page, not in a sheet.
    mutating func willShow(onPage: Bool, height: CGFloat) {
        // Leave a chat as its box takes focus and iOS says a keyboard of no
        // height shows, and never that it hides: that is a closed one.
        guard height > 0 else { return willHide() }
        guard onPage else { return }
        isUp = true
        self.height = height
    }

    /// Whichever box it was for, it is gone.
    mutating func willHide() { self = PageKeyboard() }

    /// The bottom safe area the dock holds on the window's root.
    ///
    /// It stays while the keyboard covers it: a page's bottom is whichever of
    /// the two is higher, so nothing moves for it. Only a keyboard lower than
    /// the dock (the bar an iPad shows with a hardware keyboard) needs it gone.
    func rootBottom(dockHeight: CGFloat) -> CGFloat {
        isUp && height < dockHeight + Self.homeIndicator ? 0 : DockInset.rounded(dockHeight)
    }

    private static let homeIndicator: CGFloat = 34
}
