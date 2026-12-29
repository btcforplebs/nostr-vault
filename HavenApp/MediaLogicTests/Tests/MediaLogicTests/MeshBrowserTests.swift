#if os(macOS)
import AppKit
#endif
import WebKit
import XCTest
@testable import MediaLogic

/// The mesh browser's own handler and navigation rules, with a real web view
/// and a local server in place of the mesh.
@MainActor
final class MeshBrowserTests: XCTestCase {
    private let siteA = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private let siteB = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: The handler

    private func handler(_ route: MeshPageRoute, server: CountingServer, doors: @escaping (String) -> Void = { _ in },
                         lookups: @escaping () -> Void = {}) -> FipsSchemeHandler {
        let h = FipsSchemeHandler(ingress: { npub, _ in
            doors(npub)
            return .ready(URL(string: "http://127.0.0.1:\(server.port)")!)
        }, route: { _, _ in route }, lookUp: { npub in
            lookups()
            return [FipsNodeRouteLogic.fipsAddress(npub: npub)!]
        })
        h.tunnelRequest = { viewer, _, _ in URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(viewer.path)")!) }
        return h
    }

    private func ask(_ h: FipsSchemeHandler, _ task: FakeSchemeTask, limit: TimeInterval = 10) async {
        h.webView(WKWebView(), start: task)
        await until("the page is answered", limit: limit) { task.ended }
    }

    func testFipsNodeOffIsSaidAndNothingElseRuns() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        var used = 0
        let h = handler(.blocked(.turnOnFipsNode), server: server, doors: { _ in used += 1 }, lookups: { used += 1 })
        let page = FakeSchemeTask(url("nvfips://\(siteA)/"))
        await ask(h, page)
        XCTAssertTrue(page.text.contains("Turn on FIPS Node"))
        let image = FakeSchemeTask(url("nvfips://\(siteA)/a.png"), page: url("nvfips://\(siteA)/"))
        await ask(h, image)
        XCTAssertNotNil(image.error)
        XCTAssertEqual(used, 0, "no built-in node, no lookup")
        XCTAssertEqual(server.paths, [])
    }

    func testFipsNodeReadsPort80Too() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        var doors = 0
        let h = handler(.fipsNode, server: server, doors: { _ in doors += 1 })
        let page = FakeSchemeTask(url("nvfips://\(siteA)/x"))
        await ask(h, page)
        XCTAssertEqual(page.text, "hi")
        XCTAssertEqual(server.paths, ["/x"])
        XCTAssertEqual(doors, 0, "the built-in node stays out of it")
    }

    func testASentRequestOnAnotherPortGoesOutOnce() async throws {
        let server = try CountingServer { _ in nil }
        let h = handler(.fipsNode, server: server)
        let page = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        await ask(h, page)
        XCTAssertTrue(page.text.contains("reach this site"))
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(server.paths, ["/do"], "read once, dropped, never sent again")
    }

    func testAnotherPortIsAskedAgainWhileNothingWasSent() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        let h = handler(.fipsNode, server: server)
        var asks = 0
        h.tunnelRequest = { viewer, _, _ in
            asks += 1
            // Port 1 on loopback refuses: no connection, nothing sent.
            return URLRequest(url: URL(string: "http://127.0.0.1:\(asks == 1 ? 1 : server.port)\(viewer.path)")!)
        }
        let page = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        await ask(h, page)
        XCTAssertEqual(page.text, "hi")
        XCTAssertEqual(asks, 2)
        XCTAssertEqual(server.paths, ["/do"], "the token never reaches the site")
    }

    // MARK: The built-in node on another port

    func testTheBuiltInNodeOpensAnotherPortThroughItsOwnDoor() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        var doors: [String] = []
        let h = FipsSchemeHandler(ingress: { npub, port in
            doors.append("\(npub == self.siteA):\(port)")
            return .ready(URL(string: "http://127.0.0.1:\(server.port)/door\(port)")!)
        }, route: { _, _ in .builtIn }, lookUp: { _ in XCTFail("no lookup"); return [] })
        for (address, path) in [("\(siteA)/a", "/door80/a"), ("\(siteA):8080/a", "/door8080/a"), ("\(siteA):8080/b", "/door8080/b")] {
            let page = FakeSchemeTask(url("nvfips://\(address)"))
            await ask(h, page)
            XCTAssertEqual(page.text, "hi")
            XCTAssertEqual(server.paths.last, path)
        }
        XCTAssertEqual(doors, ["true:80", "true:8080"], "one door per port, kept")
        XCTAssertEqual(server.attempts[0], "", "port 80 is read as before")
        XCTAssertEqual(server.attempts[1].count, 32)
        XCTAssertNotEqual(server.attempts[1], server.attempts[2], "fresh each time")
        // A page can't read another port of its own site.
        let image = FakeSchemeTask(url("nvfips://\(siteA):8081/x.png"), page: url("nvfips://\(siteA):8080/a"))
        await ask(h, image)
        XCTAssertNotNil(image.error)
        XCTAssertEqual(doors.count, 2)
    }

    func testTheBuiltInNodeAsksAgainOnlyWhenTheRequestNeverLeft() async throws {
        var asked = 0
        let slow = try CountingServer { _ in
            asked += 1
            return asked == 1 ? CountingServer.neverLeft : CountingServer.page("hi")
        }
        let page = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        await ask(handler(.builtIn, server: slow), page)
        XCTAssertEqual(page.text, "hi")
        XCTAssertEqual(slow.paths, ["/do", "/do"])

        // Dropped after it was sent: once only.
        let dropped = try CountingServer { _ in nil }
        let gone = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        await ask(handler(.builtIn, server: dropped), gone)
        XCTAssertTrue(gone.text.contains("reach this site"))
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(dropped.paths, ["/do"])

        // A site that makes the answer up can't know the value: its own page.
        let faker = try CountingServer { _ in CountingServer.neverLeft.replacingOccurrences(of: "{attempt}", with: "guess") }
        let shown = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        await ask(handler(.builtIn, server: faker), shown)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(faker.paths, ["/do"])
    }

    func testFipsNodeNeverGetsTheAttemptHeader() async throws {
        let base = FipsNodeRouteLogic.ingressBase(meshNpub: siteA, boundNodes: [:], useDNS: false)!
        let viewer = url("nvfips://\(siteA):8080/do")
        let viaNode = try XCTUnwrap(FipsSchemeHandler.request(for: viewer, base: base, doorPort: 8080, method: "GET"))
        XCTAssertEqual(viaNode.url?.port, 8080)
        XCTAssertNil(viaNode.value(forHTTPHeaderField: MeshSiteIngress.attemptHeader))
        let direct = try XCTUnwrap(FipsSchemeHandler.portRequest(for: viewer, address: FipsNodeRouteLogic.fipsAddress(npub: siteA)!, method: "GET"))
        XCTAssertNil(direct.value(forHTTPHeaderField: MeshSiteIngress.attemptHeader))
    }

    func testPort80IsStillAskedAgain() async throws {
        var asked = 0
        let server = try CountingServer { _ in
            asked += 1
            return asked == 1 ? nil : CountingServer.page("hi")
        }
        let page = FakeSchemeTask(url("nvfips://\(siteA)/"))
        await ask(handler(.builtIn, server: server), page)
        XCTAssertEqual(page.text, "hi")
        XCTAssertEqual(server.paths.count, 2)
    }

    func testARedirectToAnotherPortIsALinkToTap() async throws {
        let to = "http://\(siteA).fips:8080/do"
        let server = try CountingServer { _ in CountingServer.redirect(to) }
        let page = FakeSchemeTask(url("nvfips://\(siteA)/"))
        await ask(handler(.fipsNode, server: server), page)
        XCTAssertFalse(page.text.contains("http-equiv=\"refresh\""))
        XCTAssertTrue(page.text.contains("href=\"nvfips://\(siteA):8080/do\""))
    }

    /// The paired page goes through the built-in node with FIPS Node running
    /// or off; a stranger's page never does.
    func testOnlyThePairedNpubKeepsTheBuiltInNode() async throws {
        for node in [FipsNodePresence.running, .installedNotReady(.off)] {
            let server = try CountingServer { _ in CountingServer.page("hi") }
            var doors: [String] = []
            let paired: Set<String> = [siteA]
            let h = FipsSchemeHandler(ingress: { npub, _ in
                doors.append(npub)
                return .ready(URL(string: "http://127.0.0.1:\(server.port)")!)
            }, route: { npub, port in
                await .onPhone(paired: paired.contains(npub), port: port, node: { node }, appOpen: { true })
            }, lookUp: { [FipsNodeRouteLogic.fipsAddress(npub: $0)!] })
            h.tunnelRequest = { viewer, _, _ in URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(viewer.path)")!) }
            let mine = FakeSchemeTask(url("nvfips://\(siteA)/"))
            await ask(h, mine)
            XCTAssertEqual(mine.text, "hi")
            let stranger = FakeSchemeTask(url("nvfips://npub19tyuuurtud9fwzzttkqddshfuq4w6cejxvzn2md6uxn5ggr9s5gselpj5a/"))
            await ask(h, stranger)
            XCTAssertEqual(stranger.text == "hi", node == .running)
            XCTAssertEqual(doors, [siteA], "\(node)")
        }
    }

    /// Tron's review: the site's connection opens only after the first ask
    /// timed out, during the pause before the next one.
    func testASlowConnectionNeverSendsTwice() async throws {
        let server = LateServer()
        let h = FipsSchemeHandler(ingress: { _, _ in .failed }, route: { _, _ in .fipsNode },
                                  lookUp: { [FipsNodeRouteLogic.fipsAddress(npub: $0)!] })
        h.tunnelRequest = { viewer, _, _ in
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(viewer.path)")!)
            r.timeoutInterval = 2.5 // the app waits longer
            return r
        }
        let page = FakeSchemeTask(url("nvfips://\(siteA):8080/do"))
        h.webView(WKWebView(), start: page)
        try await Task.sleep(nanoseconds: 2_600_000_000)
        server.letIn()
        await until("the page is answered", limit: 30) { page.ended }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(server.heads, ["GET /do HTTP/1.1"])
    }

    func testFipsNodeInstalledMidLoadStopsTheBuiltInNode() async throws {
        var installed = false
        let server = try CountingServer { _ in installed = true; return nil }
        let h = FipsSchemeHandler(ingress: { _, _ in .ready(URL(string: "http://127.0.0.1:\(server.port)")!) },
                                  route: { _, _ in installed ? .blocked(.turnOnFipsNode) : .builtIn }, lookUp: { _ in [] })
        let page = FakeSchemeTask(url("nvfips://\(siteA)/"))
        h.webView(WKWebView(), start: page)
        await until("the first ask is in") { installed }
        // URLSession's own repeats of that first ask, not ours.
        try await Task.sleep(nanoseconds: 500_000_000)
        let first = server.paths.count
        await until("the page is answered", limit: 15) { page.ended }
        XCTAssertTrue(page.text.contains("Turn on FIPS Node"))
        XCTAssertEqual(server.paths.count, first, "no retry through the built-in node")
    }

    func testFipsNodeInstalledWhileTheDoorOpensStopsTheBuiltInNode() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        var installed = false, asks = 0
        let h = FipsSchemeHandler(ingress: { _, _ in
            asks += 1
            installed = true
            return asks == 1 ? .notReady : .ready(URL(string: "http://127.0.0.1:\(server.port)")!)
        }, route: { _, _ in installed ? .blocked(.turnOnFipsNode) : .builtIn }, lookUp: { _ in [] })
        let page = FakeSchemeTask(url("nvfips://\(siteA)/"))
        await ask(h, page)
        XCTAssertTrue(page.text.contains("Turn on FIPS Node"))
        XCTAssertEqual(asks, 1)
        XCTAssertEqual(server.paths, [])
    }

    func testAnImageAsksForTheRouteAfresh() async throws {
        let server = try CountingServer { _ in CountingServer.page("hi") }
        var route = MeshPageRoute.builtIn
        let h = FipsSchemeHandler(ingress: { _, _ in .ready(URL(string: "http://127.0.0.1:\(server.port)")!) },
                                  route: { _, _ in route }, lookUp: { _ in [] })
        await ask(h, FakeSchemeTask(url("nvfips://\(siteA)/")))
        route = .blocked(.turnOnFipsNode)
        let image = FakeSchemeTask(url("nvfips://\(siteA)/a.png"), page: url("nvfips://\(siteA)/"))
        await ask(h, image)
        XCTAssertNotNil(image.error)
        XCTAssertEqual(server.paths, ["/"])
    }

    // MARK: The web view

    private struct Browser {
        let view: BrowserPageView
        let navigation: InAppBrowserNavigation
        let handler: FipsSchemeHandler
        let server: CountingServer
    }

    private var opened: [String] = []
    private var asked: [URL] = []
    private var typed: [URL] = []

    private func browser(own: Set<String> = [], _ answer: @escaping (String) -> String?) throws -> Browser {
        opened = []; asked = []; typed = []
        let server = try CountingServer(answer: answer)
        let h = handler(.builtIn, server: server, doors: { [weak self] in self?.opened.append($0) })
        let navigation = InAppBrowserNavigation()
        navigation.onOpenMesh = { [weak self] in self?.asked.append($0) }
        navigation.onMustType = { [weak self] in self?.typed.append($0) }
        navigation.ownDevices = { own }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        InAppBrowserNavigation.keepFipsNamesOffDNS(in: config.websiteDataStore)
        config.setURLSchemeHandler(h, forURLScheme: FipsURL.scheme)
        let view = BrowserPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: config)
        view.navigationDelegate = navigation
        view.uiDelegate = navigation
        return Browser(view: view, navigation: navigation, handler: h, server: server)
    }

    /// Loads `path` from the web server, then runs `script` in it.
    private func onWebPage(_ b: Browser, _ script: String, touch: Bool) async throws {
        b.view.load(URLRequest(url: url("http://127.0.0.1:\(b.server.port)/web")))
        await until("the web page loads") { b.view.title == "web" && !b.view.isLoading }
        if touch { b.view.noteTouch() }
        _ = try? await b.view.evaluateJavaScript(script + ";0")
        try await Task.sleep(nanoseconds: 700_000_000)
    }

    private let web = CountingServer.page("<title>web</title>web")
    private func click(_ href: String) -> String {
        "var a = document.createElement('a'); a.href = '\(href)'; document.body.appendChild(a); a.click()"
    }

    func testAWebPageCannotOpenAMeshSiteByItself() async throws {
        let web = self.web
        for target in ["nvfips://\(siteB)/", "http://\(siteB).fips/", "http://\(siteB).fips:8080/"] {
            for script in ["location.href = '\(target)'", click(target)] {
                let b = try browser { _ in web }
                try await onWebPage(b, script, touch: false)
                XCTAssertEqual(opened, [], script)
                XCTAssertEqual(asked, [], "no tap, no question: \(script)")
            }
        }
        let b = try browser { _ in web }
        try await onWebPage(b, "location.href = 'nvfips://\(siteB)/'", touch: true)
        XCTAssertEqual(opened, [], "a script riding on a touch")
        XCTAssertEqual(asked, [])
    }

    func testATappedLinkAsksAndOpensOnlyOnYes() async throws {
        let web = self.web
        let b = try browser { _ in web }
        try await onWebPage(b, click("nvfips://\(siteB)/x"), touch: true)
        XCTAssertEqual(asked, [url("nvfips://\(siteB)/x")])
        XCTAssertEqual(opened, [], "nothing sent before the yes")
        b.navigation.openMesh(try XCTUnwrap(asked.first), in: b.view)
        await until("the site opens") { self.opened == [self.siteB] && b.server.paths.last == "/x" }
    }

    func testAWebRedirectCannotOpenAMeshSite() async throws {
        let web = self.web, target = "http://\(siteB).fips/"
        let b = try browser { $0 == "/go" ? CountingServer.redirect(target) : web }
        try await onWebPage(b, "location.href = '/go'", touch: false)
        XCTAssertTrue(b.server.paths.contains("/go"))
        XCTAssertEqual(opened, [])
    }

    func testAMeshPageMovesFreelyOnlyOnItsOwnSite() async throws {
        let b = try browser { CountingServer.page("<title>\($0)</title>") }
        b.navigation.openMesh(url("nvfips://\(siteA)/one"), in: b.view)
        await until("the typed site opens") { b.view.title == "/one" && !b.view.isLoading }
        _ = try? await b.view.evaluateJavaScript("location.href = '/two';0")
        await until("its own page opens") { b.view.title == "/two" && !b.view.isLoading }
        _ = try? await b.view.evaluateJavaScript("location.href = 'nvfips://\(siteB)/three';0")
        _ = try? await b.view.evaluateJavaScript("location.href = 'nvfips://\(siteA):8080/four';0")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(b.view.title, "/two")
        XCTAssertFalse(opened.contains(siteB))
        XCTAssertEqual(b.server.paths, ["/one", "/two"])
    }

    func testMyDevicesOnAnotherPortAreNeverOpenedByALink() async throws {
        let web = self.web
        let b = try browser(own: [siteB]) { _ in web }
        try await onWebPage(b, click("nvfips://\(siteB):8080/do"), touch: true)
        XCTAssertEqual(typed, [url("nvfips://\(siteB):8080/do")])
        XCTAssertEqual(asked, [])
        XCTAssertEqual(opened, [])
    }

    func testAPageCannotGoBackToAMeshSiteByItself() async throws {
        let web = self.web
        let b = try browser { $0 == "/web" ? web : CountingServer.page("<title>\($0)</title>") }
        b.navigation.openMesh(url("nvfips://\(siteA)/one"), in: b.view)
        await until("the typed site opens") { b.view.title == "/one" && !b.view.isLoading }
        b.navigation.allowedOnce = url("http://127.0.0.1:\(b.server.port)/web")
        try await onWebPage(b, "history.back()", touch: false)
        XCTAssertEqual(b.view.title, "web")
        XCTAssertEqual(b.server.paths.filter { $0 == "/one" }.count, 1)
        // The browser's own Back button goes there.
        b.navigation.goBack(in: b.view)
        await until("Back works") { b.view.title == "/one" }
    }

    /// Tron's review: Back lands on a web page, whose script goes forward to
    /// the device page the reader just left.
    func testTheBackButtonGivesThePageItLandsOnNothing() async throws {
        let web = CountingServer.page("""
        <title>web</title><script>addEventListener('pageshow', function () {
        if (sessionStorage.x) setTimeout(function () { history.forward() }, 50); sessionStorage.x = 1 })</script>
        """)
        let b = try browser(own: [siteB]) { $0 == "/web" ? web : CountingServer.page("<title>\($0)</title>") }
        b.view.load(URLRequest(url: url("http://127.0.0.1:\(b.server.port)/web")))
        await until("the web page loads") { b.view.title == "web" && !b.view.isLoading }
        b.navigation.openMesh(url("nvfips://\(siteB)/one"), in: b.view)
        await until("the typed site opens") { b.view.title == "/one" && !b.view.isLoading }
        b.navigation.goBack(in: b.view)
        await until("Back works") { b.view.title == "web" }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(b.view.title, "web")
        XCTAssertEqual(asked, [])
        // The browser's own Forward button still goes there.
        b.navigation.goForward(in: b.view)
        await until("Forward works") { b.view.title == "/one" }
    }

    // MARK: The Mac's right-click menu

    #if os(macOS)
    /// Right-clicks `link` as far as the page's own record of it, then picks Open Link.
    private func pickOpenLink(_ b: Browser, _ link: String) async throws -> Bool {
        _ = try await b.view.evaluateJavaScript("nvMenuLink = '\(link)';0", in: nil, contentWorld: BrowserPageView.menuWorld)
        let webKit = MenuTarget()
        let menu = NSMenu()
        let item = NSMenuItem(title: "Open Link", action: #selector(MenuTarget.pick), keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLink")
        item.target = webKit
        menu.addItem(item)
        b.view.willOpenMenu(menu, with: NSEvent())
        menu.performActionForItem(at: 0)
        try await Task.sleep(nanoseconds: 700_000_000)
        return webKit.picked
    }

    func testOpenLinkInTheMenuAsksLikeAClick() async throws {
        let web = self.web
        let b = try browser(own: [siteA]) { _ in web }
        try await onWebPage(b, "0", touch: false)
        var webKits = try await pickOpenLink(b, "http://\(siteB).fips/x")
        XCTAssertEqual(asked, [url("nvfips://\(siteB)/x")])
        XCTAssertEqual(opened, [], "nothing sent before the yes")
        XCTAssertFalse(webKits)
        webKits = try await pickOpenLink(b, "nvfips://\(siteA):8080/do")
        XCTAssertEqual(typed, [url("nvfips://\(siteA):8080/do")])
        XCTAssertFalse(webKits)
        webKits = try await pickOpenLink(b, "https://example.com/")
        XCTAssertTrue(webKits, "a web link stays WebKit's")
        XCTAssertEqual(asked.count, 1)
    }

    /// Tron's review: a page blocks the menu on one link, then the reader
    /// right-clicks in a frame. Real clicks; the page blocks both menus.
    func testARightClickInAFrameForgetsTheLastLink() async throws {
        let block = "<script>addEventListener('contextmenu', function (e) { e.preventDefault() })</script>"
        let page = CountingServer.page("""
        <title>web</title>\(block)<body style="margin:0"><a href="nvfips://\(siteB)/x" style="display:block;height:150px">link</a>
        <iframe style="border:0;width:300px;height:150px" srcdoc="\(block)frame"></iframe>
        """)
        let b = try browser { _ in page }
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = b.view
        window.orderBack(nil)
        defer { window.close() }
        try await onWebPage(b, "0", touch: false)
        // The page's top half is the window's upper half.
        try await rightClick(b.view, y: 225)
        let link = try await savedLink(b)
        XCTAssertEqual(link, "nvfips://\(siteB)/x")
        try await rightClick(b.view, y: 75)
        let left = try await savedLink(b)
        XCTAssertEqual(left, "", "the frame's menu has no link of the page's")
    }

    private func rightClick(_ view: BrowserPageView, y: CGFloat) async throws {
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 100, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .rightMouseDown { view.rightMouseDown(with: event) } else { view.rightMouseUp(with: event) }
        }
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    private func savedLink(_ b: Browser) async throws -> String? {
        try await b.view.evaluateJavaScript("nvMenuLink", in: nil, contentWorld: BrowserPageView.menuWorld) as? String
    }

    func testAPageCannotPutItsOwnLinkInTheMenu() async throws {
        let web = self.web
        let b = try browser { _ in web }
        let fake = "nvMenuLink = nvMenuOpen = '\("nvfips://\(siteB)/")';" + click("nvfips://\(siteB)/")
            + ";a.dispatchEvent(new MouseEvent('contextmenu', {bubbles: true}))"
        try await onWebPage(b, fake, touch: false)
        let kept = try await b.view.evaluateJavaScript("nvMenuLink + nvMenuOpen", in: nil, contentWorld: BrowserPageView.menuWorld)
        XCTAssertEqual(kept as? String, "")
        XCTAssertEqual(asked, [])
    }
    #endif
}
