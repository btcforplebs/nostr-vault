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
        if event.modifierFlags.contains(.control) { forgetMenuLink() }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        noteTouch()
        super.keyDown(with: event)
    }

    // MARK: Right-click, "Open Link"

    /// WebKit opens a menu's link as if a script had, so the navigation rules
    /// drop it. The link under the right-click is kept here, in a world the
    /// page's scripts can't reach, and the menu hands it to those rules.
    static let menuWorld = WKContentWorld.world(name: "nv-menu")
    static let menuScript = """
    addEventListener('contextmenu', function (e) {
      if (!e.isTrusted) return;
      nvMenuLink = '';
      var path = e.composedPath();
      for (var i = 0; i < path.length; i++) {
        var n = path[i];
        if (n.nodeType === 1 && /^(a|area)$/i.test(n.localName) && typeof n.href === 'string') { nvMenuLink = n.href; return; }
      }
    }, true);
    var nvMenuLink = '', nvMenuOpen = '';
    """
    private static let openItems: Set<String> = ["WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow"]

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.menuScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.menuWorld))
        super.init(frame: frame, configuration: configuration)
    }

    required init?(coder: NSCoder) { nil }

    override func rightMouseDown(with event: NSEvent) {
        forgetMenuLink()
        super.rightMouseDown(with: event)
    }

    /// Before the page sees a right-click: one in a frame never reaches the
    /// script above, so the last link must be gone by then.
    private func forgetMenuLink() {
        evaluateJavaScript("nvMenuLink = ''", in: nil, in: Self.menuWorld)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // Each menu takes its own link: one opened in a frame has none.
        evaluateJavaScript("nvMenuOpen = nvMenuLink; nvMenuLink = ''", in: nil, in: Self.menuWorld)
        for item in menu.items where Self.openItems.contains(item.identifier?.rawValue ?? "") {
            item.representedObject = MenuAction(target: item.target, action: item.action, object: item.representedObject)
            item.target = self
            item.action = #selector(openMenuLink)
        }
    }

    /// What WebKit's own item does, for a link that isn't a mesh one.
    private final class MenuAction {
        let target: AnyObject?, action: Selector?, object: Any?
        init(target: AnyObject?, action: Selector?, object: Any?) {
            self.target = target
            self.action = action
            self.object = object
        }
    }

    @objc private func openMenuLink(_ item: NSMenuItem) {
        guard let webKit = item.representedObject as? MenuAction else { return }
        evaluateJavaScript("nvMenuOpen", in: nil, in: Self.menuWorld) { [weak self] result in
            guard let self else { return }
            if let text = try? result.get() as? String, let link = URL(string: text),
               (self.navigationDelegate as? InAppBrowserNavigation)?.openMenuLink(link, in: self) == true { return }
            item.representedObject = webKit.object
            if let action = webKit.action { NSApp.sendAction(action, to: webKit.target, from: item) }
        }
    }
    #endif
}
