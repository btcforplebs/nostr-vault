import WebKit
import XCTest
@testable import MediaLogic

/// Links with `|`, `{` or `}` left raw, as people paste them and pages write
/// them. One that names a `.fips` host opens over the mesh or is refused; it
/// is never a normal website, which would send its npub to DNS. Android:
/// FipsUrl.hostOf. Every site here is made up.
@MainActor
final class FipsRawLinkTests: XCTestCase {
    private let npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"

    /// As written, and as the mesh page's address has it.
    private let tails = [
        ("/a|b", "/a%7Cb"), ("/a{b}", "/a%7Bb%7D"),
        ("/?a|b", "/?a%7Cb"), ("/?a={b}", "/?a=%7Bb%7D"), ("?a|b", "/?a%7Cb"),
        ("/#a|b", "/#a%7Cb"), ("/#{b}", "/#%7Bb%7D"), ("#{b}", "/#%7Bb%7D"),
        ("/a|b?c={d}#e|f", "/a%7Cb?c=%7Bd%7D#e%7Cf"),
    ]

    /// The same link every way the system makes one: from text, from raw bytes, as WebKit does.
    private func urls(_ text: String) throws -> [URL] {
        let bytes = Array(text.utf8)
        return [try XCTUnwrap(URL(string: text), text),
                try XCTUnwrap(URL(dataRepresentation: Data(bytes), relativeTo: nil), text),
                try XCTUnwrap(CFURLCreateAbsoluteURLWithBytes(nil, bytes, bytes.count, CFStringBuiltInEncodings.UTF8.rawValue, nil, true),
                              text) as URL]
    }

    // MARK: Taps, typing, redirects, saved sites

    func testARawLinkIsAMeshLink() throws {
        for (raw, clean) in tails {
            for host in ["http://\(npub).fips", "https://\(npub.uppercased()).FIPS.", "http://\(npub).fips:8080"] {
                let port = host.hasSuffix(":8080") ? ":8080" : ""
                let viewer = URL(string: "nvfips://\(npub)\(port)\(clean)")!
                for url in try urls(host + raw) {
                    for inApp in [true, false] { XCTAssertEqual(FipsURL.route(url, inApp: inApp), .mesh(viewer), host + raw) }
                    for fromMesh in [true, false] {
                        XCTAssertEqual(FipsURL.navigation(to: url, isMainFrame: true, fromMesh: fromMesh), .load(viewer))
                        XCTAssertEqual(FipsURL.navigation(to: url, isMainFrame: false, fromMesh: fromMesh), .refuse)
                    }
                    XCTAssertFalse(PrivateHostGuard.allows(url), "no preview card or picture asks for it")
                    let saved = try XCTUnwrap(SavedSite.address(for: url))
                    XCTAssertEqual(saved, "http://\(npub).fips\(port)\(clean)")
                    let site = SavedSite(name: "", address: saved)
                    XCTAssertTrue(site.isMesh)
                    XCTAssertEqual(site.url.map { FipsURL.route($0, inApp: true) }, .mesh(viewer))
                }
            }
        }
    }

    func testARawLinkOnANameThatIsNoNpubIsRefused() throws {
        for (raw, _) in tails {
            for url in try urls("http://site.fips" + raw) {
                XCTAssertEqual(FipsURL.route(url, inApp: false), .refusedFips, raw)
                XCTAssertEqual(FipsURL.navigation(to: url, isMainFrame: true, fromMesh: false), .refuse, raw)
                XCTAssertNil(SavedSite.address(for: url))
            }
        }
    }

    func testTypedAndRedirected() throws {
        let page = URL(string: "nvfips://\(npub)/x")!
        for (raw, clean) in tails {
            let viewer = URL(string: "nvfips://\(npub)\(clean)")!
            for typed in ["\(npub).fips\(raw)", "http://\(npub).fips\(raw)", "  https://\(npub).fips\(raw) "] {
                let url = try XCTUnwrap(FipsURL.typedURL(typed), typed)
                XCTAssertEqual(FipsURL.route(url, inApp: true), .mesh(viewer), typed)
            }
            XCTAssertEqual(FipsURL.redirectTarget("http://\(npub).fips\(raw)", from: page), viewer, raw)
            XCTAssertNil(FipsURL.redirectTarget("http://site.fips\(raw)", from: page), raw)
        }
        XCTAssertEqual(FipsURL.redirectTarget("/a|b?{c}", from: page)?.absoluteString, "nvfips://\(npub)/a%7Cb?%7Bc%7D")
    }

    /// Links in posts, profiles and messages: found whole, and still mesh links.
    func testALinkInWrittenText() throws {
        for raw in ["/a|b", "/?a={b}", "/#a|b"] {
            for text in ["http://\(npub).fips\(raw)", "\(npub).fips\(raw)"] {
                let link = try XCTUnwrap(ProfileBioLinks.links(in: "see \(text) now").first, text)
                guard case .mesh = FipsURL.route(link.url, inApp: false) else { return XCTFail(text) }
            }
        }
    }

    /// `http:<npub>.fips/` reads as having no host here, but a browser fills
    /// the slashes in and finds one: it is never handed to another browser.
    func testALinkWithoutItsSlashesStaysInTheBrowser() throws {
        for text in ["http:\(npub).fips/a|b", "http:/\(npub).fips/", "https:///\(npub).fips/"] {
            let url = try XCTUnwrap(URL(string: text), text)
            XCTAssertEqual(FipsURL.route(url, inApp: false), .web(url), text)
            XCTAssertFalse(PrivateHostGuard.allows(url), text)
        }
        let web = URL(string: "https://example.com/a|b")!
        XCTAssertEqual(FipsURL.route(web, inApp: false), .system, "a normal page still follows the setting")
    }

    // MARK: A real web view

    private var asked: [String] = []
    private var doors: [String] = []

    private func browser(_ server: CountingServer) async throws -> (BrowserPageView, InAppBrowserNavigation) {
        asked = []; doors = []
        let handler = FipsSchemeHandler(ingress: { [weak self] npub, _ in
            self?.doors.append(npub)
            return .ready(URL(string: "http://127.0.0.1:\(server.port)")!)
        }, route: { _, _ in .builtIn }, lookUp: { _ in [] })
        let navigation = InAppBrowserNavigation()
        navigation.onOpenMesh = { [weak self] in self?.asked.append($0.absoluteString) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        InAppBrowserNavigation.keepFipsNamesOffDNS(in: config.websiteDataStore)
        config.setURLSchemeHandler(handler, forURLScheme: FipsURL.scheme)
        let compiled = await InAppBrowserNavigation.compileBlockRules()
        config.userContentController.add(try XCTUnwrap(compiled))
        let view = BrowserPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: config)
        view.navigationDelegate = navigation
        view.uiDelegate = navigation
        return (view, navigation)
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testATappedRawLinkAsksForTheMeshSite() async throws {
        let page = CountingServer.page("<title>web</title>")
        let server = try CountingServer { _ in page }
        let (view, navigation) = try await browser(server)
        view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/web")!))
        try await until("the web page loads") { view.title == "web" && !view.isLoading }
        for (raw, clean) in tails {
            asked = []
            view.noteTouch()
            _ = try? await view.evaluateJavaScript(
                "var a = document.createElement('a'); a.href = 'http://\(npub).fips\(raw)'; document.body.appendChild(a); a.click();0")
            try await until("the question for \(raw)") { !self.asked.isEmpty }
            XCTAssertEqual(asked, ["nvfips://\(npub)\(clean)"], raw)
        }
        XCTAssertEqual(doors, [], "nothing sent before the yes")
        withExtendedLifetime(navigation) {}
    }

    func testAPagesRawRequestsStayOnTheMesh() async throws {
        let page = CountingServer.page("<title>mesh</title>")
        let server = try CountingServer { _ in page }
        let (view, navigation) = try await browser(server)
        navigation.openMesh(URL(string: "nvfips://\(npub)/start?a|{b}")!, in: view)
        try await until("the site opens") { view.title == "mesh" && !view.isLoading }
        // Its own files, raw characters and all, come over the mesh. The
        // same host as http is blocked before a lookup.
        let script = """
        const own = [], out = [];
        for (const t of ['/a|b', '/{c}', '/?d|{e}']) {
          own.push(await fetch('nvfips://\(npub)' + t).then(r => r.status, () => 0));
          out.push(await fetch('http://\(npub).fips' + t, {mode: 'no-cors'}).then(() => 'sent', () => 'blocked'));
        }
        return own.join() + ' ' + out.join();
        """
        let result = try await view.callAsyncJavaScript(script, contentWorld: .page)
        XCTAssertEqual(result as? String, "200,200,200 blocked,blocked,blocked")
        XCTAssertEqual(Set(doors), [npub])
        XCTAssertEqual(server.paths.count, 4, "\(server.paths)")
    }

    func testALinkWithoutItsSlashesIsCaughtWhenItLoads() async throws {
        let page = CountingServer.page("<title>mesh</title>")
        let server = try CountingServer { _ in page }
        for text in ["http:\(npub).fips/a|b", "http:///\(npub).fips/a|b"] {
            let (view, navigation) = try await browser(server)
            let url = try XCTUnwrap(URL(string: text))
            navigation.allowedOnce = url
            view.load(URLRequest(url: url))
            try await Task.sleep(nanoseconds: 1_000_000_000)
            XCTAssertNotEqual(view.url?.scheme, "http", text)
            XCTAssertNotEqual(navigation.loading?.scheme, "http", "\(text) was let through as a web page")
        }
    }
}
