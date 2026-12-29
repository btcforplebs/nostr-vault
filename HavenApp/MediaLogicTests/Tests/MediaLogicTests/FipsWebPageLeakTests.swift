import Network
import WebKit
import XCTest
@testable import MediaLogic

/// A normal web page that names a `.fips` site: the name never reaches DNS,
/// also where WebKit acts before it asks the app. Every site is made up.
@MainActor
final class FipsWebPageLeakTests: XCTestCase {
    private let npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: X's open-in-Safari wrapper

    private var wrapped: [String] {
        let target = "http://\(npub).fips/a".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return ["x-safari-http://\(npub).fips/a", "X-Safari-HTTPS://\(npub).FIPS/a", "x-safari-https://redirect.x.com/?url=\(target)"]
    }

    func testAWrappedFipsLinkInTheAppIsAMeshLink() {
        for link in wrapped {
            for inApp in [true, false] { XCTAssertEqual(FipsURL.route(url(link), inApp: inApp), .mesh(url("nvfips://\(npub)/a")), link) }
        }
        XCTAssertEqual(FipsURL.route(url("x-safari-http://site.fips/a"), inApp: true), .refusedFips)
        XCTAssertEqual(FipsURL.route(url("x-safari-https://example.com/a"), inApp: true), .system, "as before")
    }

    func testAWrappedFipsLinkIsNeverHandedOn() {
        for link in wrapped + ["x-safari-http:\(npub).fips/a", "x-safari-https://\(npub).fips/?url=https%3A%2F%2Fexample.com",
                               "x-safari-nvfips://\(npub)/", "x-safari-x-safari-http://\(npub).fips/"] {
            XCTAssertEqual(FipsURL.handoff(for: url(link)), .refuse, link)
        }
        XCTAssertEqual(FipsURL.handoff(for: url("x-safari-https://example.com/a")), .ask)
    }

    func testATappedWrappedLinkAsksForTheMeshSite() async throws {
        for link in wrapped {
            let b = try browser(tappable: link)
            try await open(b)
            _ = try? await b.view.evaluateJavaScript("document.getElementById('a').click();0")
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertEqual(asked, [], "a script's click: \(link)")
            b.view.noteTouch()
            _ = try? await b.view.evaluateJavaScript("document.getElementById('a').click();0")
            try await until("the question for \(link)") { !self.asked.isEmpty }
            XCTAssertEqual(asked, ["nvfips://\(npub)/a"], link)
            XCTAssertEqual(external, [], "never the system browser")
        }
    }

    // MARK: Names WebKit looks up by itself

    /// A server stands in for the proxy that isn't there: what reaches it did not go to DNS.
    func testATappedFipsLinkGoesToTheDeadEndAndNothingElseDoes() async throws {
        for link in ["http://\(npub).fips:8080/a", "http://\(npub).fips.:8080/a", "https://\(npub).FIPS/a"] {
            let nowhere = try CountingServer { _ in nil }
            let b = try browser(tappable: link, nowhere: nowhere)
            try await open(b)
            XCTAssertEqual(nowhere.paths, [], "the web page itself loads as before")
            b.view.noteTouch()
            _ = try? await b.view.evaluateJavaScript("document.getElementById('a').click();0")
            try await until("WebKit's early connection to \(link)") { !nowhere.paths.isEmpty }
            XCTAssertTrue(nowhere.paths.allSatisfy { $0.lowercased().hasPrefix("\(npub).fips") }, "\(nowhere.paths)")
            XCTAssertEqual(asked.count, 1, "and the reader is asked")
        }
    }

    func testTheBrowsersStoreHasTheDeadEndBeforeItsWebView() throws {
        let store = WKWebsiteDataStore.nonPersistent()
        InAppBrowserNavigation.keepFipsNamesOffDNS(in: store)
        XCTAssertEqual(store.proxyConfigurations.map(\.matchDomains), [["fips"]], "no other host")
        XCTAssertEqual(store.proxyConfigurations.map(\.allowFailover), [false], "no way around it")
        // The model can't be built here, so its source is read.
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let model = try String(contentsOf: app.appendingPathComponent("HavenApp/Views/WebViewer/InAppBrowserModel.swift"), encoding: .utf8)
        let kept = try XCTUnwrap(model.range(of: "InAppBrowserNavigation.keepFipsNamesOffDNS(in: config.websiteDataStore)"))
        let made = try XCTUnwrap(model.range(of: "= BrowserPageView("))
        XCTAssertLessThan(kept.lowerBound, made.lowerBound)
        XCTAssertEqual(model.components(separatedBy: "BrowserPageView(").count, 2, "one place makes the web view")
    }

    // MARK: A real web view

    private struct Browser {
        let view: BrowserPageView
        let navigation: InAppBrowserNavigation
        let server: CountingServer
    }

    private var asked: [String] = []
    private var external: [String] = []

    private func browser(tappable link: String, nowhere: CountingServer? = nil) throws -> Browser {
        asked = []; external = []
        let page = CountingServer.page("<title>web</title><a id=a href='\(link)'>x</a>")
        let server = try CountingServer { _ in page }
        let navigation = InAppBrowserNavigation()
        navigation.onOpenMesh = { [weak self] in self?.asked.append($0.absoluteString) }
        navigation.onExternal = { [weak self] in self?.external.append($0.absoluteString) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        InAppBrowserNavigation.keepFipsNamesOffDNS(in: config.websiteDataStore,
                                                   port: nowhere.map { NWEndpoint.Port(rawValue: UInt16($0.port))! } ?? 1)
        let view = BrowserPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: config)
        view.navigationDelegate = navigation
        view.uiDelegate = navigation
        return Browser(view: view, navigation: navigation, server: server)
    }

    private func open(_ b: Browser) async throws {
        b.view.load(URLRequest(url: url("http://127.0.0.1:\(b.server.port)/web")))
        try await until("the web page loads") { b.view.title == "web" && !b.view.isLoading }
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), what)
    }
}
