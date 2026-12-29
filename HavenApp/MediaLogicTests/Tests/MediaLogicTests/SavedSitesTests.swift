import WebKit
import XCTest
@testable import MediaLogic

/// Saved sites in the in-app browser: what can be saved, the file, the port
/// rule for a tap in the list, and that a page can't reach any of it. Every
/// site here is made up.
@MainActor
final class SavedSitesTests: XCTestCase {
    private let mine = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private let other = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private var folder: URL!
    private var file: SavedSitesFile!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("saved-sites-\(UUID().uuidString)")
        file = SavedSitesFile(url: folder.appendingPathComponent("Haven/saved_sites.json"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func url(_ s: String) -> URL { URL(string: s)! }
    private func address(_ s: String) -> String? { SavedSite.address(for: url(s)) }
    private func names(_ store: SavedSitesStore) -> [String] { store.sites.map(\.name) }
    private func filled(_ names: [String]) -> SavedSitesStore {
        let store = SavedSitesStore(file: file)
        for name in names { store.save(address: "https://\(name).example/", name: name) }
        return store
    }
    private func damage(_ text: String) throws -> Data {
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file.url)
        return Data(text.utf8)
    }

    // MARK: What can be saved

    func testFipsSitesOnAnyPortAndWebPagesCanBeSaved() {
        XCTAssertEqual(address("nvfips://\(mine)/a?b=1#c"), "http://\(mine).fips/a?b=1#c")
        XCTAssertEqual(address("nvfips://\(mine):8080/"), "http://\(mine).fips:8080/")
        XCTAssertEqual(address("http://\(mine).fips:80"), "http://\(mine).fips/")
        XCTAssertEqual(address("HTTPS://Example.COM"), "https://example.com/")
        XCTAssertEqual(address("https://example.com:443/A"), "https://example.com/A")
        XCTAssertEqual(address("http://example.com:8080/a%20b"), "http://example.com:8080/a%20b")
        XCTAssertEqual(address("https://me:secret@example.com/"), "https://example.com/", "no password on disk")
        XCTAssertEqual(address("nvfips://me:secret@\(mine):81/"), "http://\(mine).fips:81/")
    }

    func testNothingElseCanBeSaved() {
        for bad in ["about:blank", "data:text/html,hi", "javascript:alert(1)", "file:///etc/hosts", "blob:https://example.com/1",
                    "nostr:\(mine)", "lightning:lnbc1", "mailto:a@example.com", "nvleave:https%3A%2F%2Fexample.com",
                    "http://site.fips/", "https://a.\(mine).fips/", "nvfips://site/", "ftp://example.com/", "nostrvault://x"] {
            XCTAssertNil(address(bad), bad)
            XCTAssertFalse(SavedSitesStore(file: file).save(address: bad, name: "x"), bad)
        }
        XCTAssertNil(address("https://example.com/" + String(repeating: "a", count: SavedSite.maxAddressLength)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    }

    func testTheSavedAddressOpensTheSamePage() throws {
        for page in ["nvfips://\(mine):8080/a?b=1#c", "nvfips://\(mine)/"] {
            let saved = try XCTUnwrap(address(page))
            XCTAssertEqual(FipsURL.route(url(saved), inApp: true), .mesh(url(page)))
            XCTAssertEqual(address(saved), saved, "saving it again is the same site")
        }
    }

    // MARK: Names

    func testTheNameStartsAsThePagesTitle() {
        let site = "http://\(mine).fips:8080/"
        XCTAssertEqual(SavedSite.suggestedName(title: "  My\n printer ", address: site), "My printer")
        let host = "npub1690jj…9keeq0.fips"
        XCTAssertEqual(SavedSite.suggestedName(title: "", address: site), host)
        XCTAssertEqual(SavedSite.suggestedName(title: "Can't reach this site", address: site), host, "the browser's own page")
        XCTAssertEqual(SavedSite.suggestedName(title: nil, address: "https://example.com/a"), "example.com")
    }

    func testAPageCannotDressUpItsName() {
        XCTAssertEqual(SavedSite.cleanName("a\u{202E}b\u{0000}c\u{2066}"), "ab c")
        XCTAssertEqual(SavedSite.cleanName("\u{200B}\u{200D}"), "")
        XCTAssertEqual(SavedSite.cleanName("👩‍👩‍👧 home"), "👩‍👩‍👧 home")
        XCTAssertEqual(SavedSite.cleanName(String(repeating: "x", count: 5000)).count, SavedSite.maxNameLength)
    }

    func testTheListShowsTheHostAndPort() {
        func shown(_ a: String) -> String { SavedSite(name: "", address: a).shownAddress }
        XCTAssertEqual(shown("http://\(mine).fips:8080/"), "npub1690jj…9keeq0.fips:8080/")
        XCTAssertEqual(shown("http://\(mine).fips/"), "npub1690jj…9keeq0.fips")
        XCTAssertEqual(shown("https://example.com/"), "example.com")
        XCTAssertEqual(shown("http://example.com/a?b"), "http://example.com/a?b")
    }

    // MARK: The list

    func testSaveRenameMoveRemoveAndReadBack() {
        let store = filled(["a", "b", "c", "d"])
        store.save(address: "https://b.example/", name: "B")
        XCTAssertEqual(names(store), ["a", "B", "c", "d"], "the same address is renamed, not added twice")
        store.rename(store.sites[0], to: "  ")
        XCTAssertEqual(store.sites[0].name, "a.example", "never a blank row")
        store.rename(store.sites[0], to: "A")
        store.move(from: [0], to: 3)
        XCTAssertEqual(names(store), ["B", "c", "A", "d"])
        store.move(from: [3], to: 0)
        XCTAssertEqual(names(store), ["d", "B", "c", "A"])
        store.move(from: [1], to: 1)
        store.move(from: [1], to: 2)
        XCTAssertEqual(names(store), ["d", "B", "c", "A"], "dropped where it was")
        store.move(from: [0], to: 4)
        XCTAssertEqual(names(store), ["B", "c", "A", "d"])
        store.move(store.sites[0], by: -1)
        store.move(store.sites[3], by: 1)
        store.move(store.sites[1], by: 1)
        XCTAssertEqual(names(store), ["B", "A", "c", "d"])
        store.remove(store.sites[0])
        XCTAssertEqual(names(store), ["A", "c", "d"])
        XCTAssertEqual(SavedSitesStore(file: file).sites, store.sites, "the next start reads the same list")
    }

    func testTheFileIsLeftOutOfBackups() throws {
        _ = filled(["a"])
        XCTAssertEqual(try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    // MARK: A damaged file

    func testADamagedFileIsKeptAndNeverWrittenOver() throws {
        let sound = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"a","address":"https://a.example/"}"#
        for text in ["", "{", "[]", "\u{0}\u{1}", #"{"version":2,"sites":[]}"#, #"{"version":1}"#,
                     #"{"version":1,"sites":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"a","address":"file:///etc/hosts"}]}"#,
                     #"{"version":1,"sites":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"a","address":""}]}"#,
                     #"{"version":1,"sites":[\#(sound),\#(sound)]}"#] {
            let bytes = try damage(text)
            let store = SavedSitesStore(file: file)
            XCTAssertTrue(store.unreadable, text)
            XCTAssertFalse(store.save(address: "https://b.example/", name: "b"), text)
            store.move(from: [], to: 0)
            XCTAssertEqual(try Data(contentsOf: file.url), bytes, text)
        }
        _ = try damage(#"{"version":1,"sites":[\#(sound)]}"#)
        XCTAssertEqual(names(SavedSitesStore(file: file)), ["a"], "the sound one reads")
    }

    func testAFileDamagedWhileTheAppRunsIsNotWrittenOver() throws {
        let store = filled(["a", "b"]), site = store.sites[0]
        let bytes = try damage("half a fi")
        store.remove(site)
        XCTAssertTrue(store.unreadable)
        XCTAssertEqual(try Data(contentsOf: file.url), bytes)
    }

    func testANewListKeepsTheOldFile() throws {
        let bytes = try damage("half a fi")
        let store = SavedSitesStore(file: file)
        store.startNewList()
        XCTAssertFalse(store.unreadable)
        XCTAssertTrue(store.save(address: "https://b.example/", name: "b"))
        let kept = try FileManager.default.contentsOfDirectory(at: file.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("saved_sites.unreadable-") }
        XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [bytes])
        store.startNewList()
        XCTAssertEqual(names(store), ["b"], "a list that reads is never set aside")
    }

    func testAChangeTheDiskRefusesIsSaidAndUndone() throws {
        let store = filled(["a", "b"])
        let home = file.url.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home) }
        store.remove(store.sites[0])
        XCTAssertTrue(store.changeFailed)
        XCTAssertEqual(names(store), ["a", "b"])
    }

    // MARK: The port rule

    func testATapInTheListOpensOnlyTheExactAddressOnMyDevice() throws {
        let saved = url("nvfips://\(mine):8080/panel?x=1")
        func may(_ to: String, typed: URL? = nil, saved: URL? = nil) -> Bool {
            MeshPageRules.mayLoad(url(to), typedSite: typed, savedPage: saved, ownDevices: [mine])
        }
        XCTAssertFalse(may(saved.absoluteString), "not without the tap")
        XCTAssertTrue(may(saved.absoluteString, saved: saved))
        for near in ["nvfips://\(mine):8080/", "nvfips://\(mine):8080/panel", "nvfips://\(mine):8080/panel?x=2",
                     "nvfips://\(mine):8081/panel?x=1"] {
            XCTAssertFalse(may(near, saved: saved), near)
        }
        XCTAssertTrue(may("nvfips://\(mine):8080/other", typed: url("nvfips://\(mine):8080/")), "typing covers the site, as before")
        XCTAssertFalse(may("nvfips://\(mine):8081/", typed: url("nvfips://\(mine):8080/")))
        XCTAssertTrue(may("nvfips://\(mine)/"), "port 80 needs neither")
        XCTAssertTrue(may("nvfips://\(other):8080/"), "nor does someone else's site")
        // What the list hands over is that exact address again.
        let kept = SavedSite(name: "", address: try XCTUnwrap(SavedSite.address(for: saved)))
        XCTAssertEqual(FipsURL.route(try XCTUnwrap(kept.url), inApp: true), .mesh(saved))
    }

    func testSavingASiteChangesNothingForLinks() {
        SavedSitesStore(file: file).save(address: "http://\(mine).fips:8080/", name: "mine")
        for from in ["https://example.com/", "nvfips://\(other)/", "nvfips://\(mine)/"] {
            let to = url("nvfips://\(mine):8080/")
            XCTAssertEqual(MeshPageRules.verdict(to: to, from: url(from), byLink: true, touched: true, ownDevices: [mine]), .mustType)
            XCTAssertEqual(MeshPageRules.verdict(to: to, from: url(from), byLink: true, touched: false, ownDevices: [mine]), .drop)
            XCTAssertEqual(MeshPageRules.verdict(to: to, from: url(from), byLink: false, touched: true, ownDevices: [mine]), .drop)
        }
    }

    // MARK: A page

    /// A real web view with the browser's rules, on a site saved and opened
    /// from the list: its links and scripts still open no other port of mine.
    func testASavedPageGetsNoNewPowers() async throws {
        let page = CountingServer.page("<title>panel</title>")
        let server = try CountingServer { _ in page }
        var read: [String] = []
        let handler = FipsSchemeHandler(ingress: { _, _ in .ready(URL(string: "http://127.0.0.1:\(server.port)")!) },
                                        route: { _, _ in .fipsNode },
                                        lookUp: { [FipsNodeRouteLogic.fipsAddress(npub: $0)!] })
        handler.tunnelRequest = { viewer, _, _ in
            read.append(viewer.absoluteString)
            return URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(viewer.path)")!)
        }
        let navigation = InAppBrowserNavigation()
        var mustType: [URL] = [], asked: [URL] = []
        navigation.onMustType = { mustType.append($0) }
        navigation.onOpenMesh = { asked.append($0) }
        navigation.ownDevices = { [self.mine] }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: FipsURL.scheme)
        let view = BrowserPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: config)
        view.navigationDelegate = navigation
        view.uiDelegate = navigation

        let saved = "nvfips://\(mine):8080/panel"
        navigation.openMesh(url(saved), in: view)
        for _ in 0..<200 where view.title != "panel" || view.isLoading { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(read, [saved])
        XCTAssertNil(navigation.loading, "the page is on screen, so the star may save it")

        let link = "var a = document.createElement('a'); a.href = 'nvfips://\(mine):8081/do'; document.body.appendChild(a); a.click();0"
        _ = try? await view.evaluateJavaScript("location.href = 'nvfips://\(mine):8081/do';0")
        _ = try? await view.evaluateJavaScript(link)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(mustType, [], "no tap, not even a question")
        view.noteTouch()
        _ = try? await view.evaluateJavaScript(link)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(mustType, [url("nvfips://\(mine):8081/do")])
        XCTAssertEqual(asked, [])
        XCTAssertEqual(read, [saved], "nothing else was asked for")

        let bridge = try await view.evaluateJavaScript("typeof (window.webkit && window.webkit.messageHandlers && Object.keys(window.webkit.messageHandlers)[0])")
        XCTAssertEqual(bridge as? String, "undefined", "no way from the page into the app")
    }

    // MARK: Wiring (the views can't be built here, so their source is read)

    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: app.appendingPathComponent("HavenApp/Views/WebViewer/\(name).swift"), encoding: .utf8)
    }

    /// Every app file that holds `text`, by name.
    private func files(with text: String) throws -> Set<String> {
        var found: Set<String> = []
        for root in ["HavenApp", "HavenApp-iOS", "NostrVaultShare", "NostrVaultWidgets"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: app.appendingPathComponent(root), includingPropertiesForKeys: nil))
            for case let item as URL in walker where item.pathExtension == "swift" {
                if try String(contentsOf: item, encoding: .utf8).contains(text) { found.insert(item.lastPathComponent) }
            }
        }
        return found
    }

    func testOnlyTheBrowsersOwnScreensReachTheList() throws {
        XCTAssertEqual(try files(with: "SavedSitesStore"),
                       ["SavedSitesStore.swift", "SavedSitesView.swift", "SavedSiteStar.swift", "InAppBrowserView.swift"])
        XCTAssertEqual(try files(with: "SavedSitesFile"), ["SavedSitesStore.swift", "SavedSitesFile.swift"])
        XCTAssertEqual(try files(with: ".openSaved("), ["InAppBrowserView.swift"], "only a tap in the list counts as typing")
        XCTAssertEqual(try source("InAppBrowserModel").components(separatedBy: "savedPage = ").count, 2, "set in openSaved only")
        for name in ["InAppBrowserModel", "InAppBrowserNavigation", "BrowserPageView"] {
            XCTAssertFalse(try source(name).contains("WKScriptMessage"), "\(name): no script handlers")
        }
    }

    func testTheListFetchesNothingAndLogsNothing() throws {
        for name in ["SavedSite", "SavedSitesFile", "SavedSitesStore", "SavedSitesView", "SavedSiteStar"] {
            let text = try source(name)
            for banned in ["URLSession", "AsyncImage", "AvatarView", "LinkPreview", "WKWebView(", "print(", "NSLog", "Logger",
                           "os_log", "addLog", "UserDefaults", "AppStorage", "NostrService", "ConfigService"] {
                XCTAssertFalse(text.contains(banned), "\(name): \(banned)")
            }
        }
    }

    /// The Mac's Go menu opens the browser with no page: no main window, no shortcut, no site.
    func testTheGoMenuOpensTheListAndNoSite() throws {
        let menus = try String(contentsOf: app.appendingPathComponent("HavenApp/Views/MenuBarStatusView.swift"), encoding: .utf8)
        let go = try XCTUnwrap(menus.range(of: "CommandMenu(\"Go\")").map { String(menus[$0.upperBound...]) })
        let item = try XCTUnwrap(go.range(of: "Button(\"Saved Sites\") { InAppBrowser.openMeshBrowser() }"))
        XCTAssertFalse(go[item.upperBound...].contains(".keyboardShortcut("))
        let browser = try source("InAppBrowser")
        let blank = try XCTUnwrap(browser.range(of: "static func openMeshBrowser() {"))
        XCTAssertTrue(browser[blank.upperBound...].prefix(30).contains("open(nil)"))
        XCTAssertFalse(browser.contains("MacWindow."), "its own window, with the main one closed too")
    }
}
