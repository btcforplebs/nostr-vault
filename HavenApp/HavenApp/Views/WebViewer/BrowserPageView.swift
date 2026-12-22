import WebKit

/// The browser's web view, which remembers the reader's last touch. WebKit
/// calls a page's own `a.click()` an activated link, so the link alone can't
/// tell a tap from a script (`MeshPageRules.verdict`).
final class BrowserPageView: WKWebView {
    private var lastTouch: TimeInterval?

    /// Whether the reader just touched the page. One touch answers once, so a
    /// page can't ask again and again on it.
    func takeTouch() -> Bool {
        defer { lastTouch = nil }
        #if os(iOS)
        // VoiceOver and Switch Control activate a link with no touch.
        if UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning { return true }
        #endif
        return MeshPageRules.isTouch(at: lastTouch, now: ProcessInfo.processInfo.systemUptime)
    }

    func noteTouch() { lastTouch = ProcessInfo.processInfo.systemUptime }

    #if os(iOS)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches { noteTouch() }
        return super.hitTest(point, with: event)
    }
    #else
    override func mouseDown(with event: NSEvent) {
        noteTouch()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        noteTouch()
        super.keyDown(with: event)
    }
    #endif
}
