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
        let h = FipsSchemeHandler(ingress: { npub in
            doors(npub)
            return .ready(URL(string: "http://127.0.0.1:\(server.port)")!)
        }, route: { _ in route }, lookUp: { npub in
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
        b.navigation.historyButton = Date()
        b.view.goBack()
        await until("Back works") { b.view.title == "/one" }
    }
}
