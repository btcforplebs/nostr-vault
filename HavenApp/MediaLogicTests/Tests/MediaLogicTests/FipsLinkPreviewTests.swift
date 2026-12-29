import Network
import SwiftUI
import XCTest
@testable import MediaLogic

/// Preview cards for `.fips` links: a tap and nothing else reads the site,
/// through FIPS Node, from that one site. The site is a server on this
/// machine; every request it gets is kept.
@MainActor
final class FipsLinkPreviewTests: XCTestCase {
    private static let npub = npub(byte: 7)
    private static let other = npub(byte: 9)

    private static func npub(byte: UInt8) -> String {
        Bech32.encode(hrp: "npub", data: Data(repeating: byte, count: 32))!
    }

    private func link(_ path: String = "/fips-directory", _ npub: String = FipsLinkPreviewTests.npub) -> URL {
        URL(string: "http://\(npub).fips\(path)")!
    }

    private final class Flags: @unchecked Sendable {
        var on = true
        var block: String?
        var lookups = 0
        var answers: [String]?
        var asked: [String] = []
    }

    private var site: TestSite!
    private var flags: Flags!

    override func setUp() async throws {
        site = try await TestSite()
        flags = Flags()
    }

    override func tearDown() async throws { site.stop() }

    private func reader() -> FipsLinkPreview {
        let flags = flags!, port = site.port
        return FipsLinkPreview(
            enabled: { flags.on },
            nodeBlock: { flags.block },
            lookUp: { npub in
                flags.lookups += 1
                return flags.answers ?? [FipsNodeRouteLogic.fipsAddress(npub: npub)!]
            },
            request: { viewer, address in
                // The real request, sent to this machine instead.
                guard var real = FipsSchemeHandler.portRequest(for: viewer, address: address, method: "GET"),
                      var parts = real.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return nil }
                flags.asked.append(real.url!.absoluteString)
                parts.percentEncodedHost = "127.0.0.1"
                parts.port = Int(port)
                real.url = parts.url
                return real
            })
    }

    private func html(_ head: String) -> String { "<html><head>\(head)</head><body></body></html>" }

    private var fullPage: String {
        html("""
        <title>Plain</title><meta property="og:title" content="FIPS Directory &amp; more">
        <meta property="og:description" content="Sites on the mesh"><meta property="og:image" content="/cover.png">
        """)
    }

    // MARK: - Which links

    func testOnlyAnNpubsOwnSiteOnTheWebPort() {
        XCTAssertNotNil(FipsLinkPreview.site(for: link()))
        XCTAssertNotNil(FipsLinkPreview.site(for: URL(string: "HTTP://\(Self.npub.uppercased()).FIPS:80/a?b=1")!))
        XCTAssertEqual(FipsLinkPreview.site(for: link("/a?b=1#c"))?.absoluteString, "nvfips://\(Self.npub)/a?b=1")
        var typo = Array(Self.npub); typo[20] = typo[20] == "q" ? "p" : "q"
        for bad in ["http://\(Self.npub).fips:8080/", "https://\(Self.npub).fips:443/", "http://site.fips/", "http://fips/",
                    "http://\(String(typo)).fips/", "http://a.\(Self.npub).fips/", "http://\(Self.npub).fips.example.com/",
                    "https://example.com/\(Self.npub).fips", "ftp://\(Self.npub).fips/", "http://127.0.0.1/", "http://[fd00::1]/"] {
            XCTAssertNil(FipsLinkPreview.site(for: URL(string: bad)!), bad)
        }
    }

    /// Raw `|`, `{` and `}`: the `.fips` card, never the card that fetches by itself.
    func testRawCharactersInALinkChangeNothing() async throws {
        for (raw, asked) in [("/a|b", "/a%7Cb"), ("/a{b}", "/a%7Bb%7D"), ("/?a|b={c}", "/?a%7Cb=%7Bc%7D"),
                             ("/#a|b", "/"), ("/#{b}", "/")] {
            for url in [link(raw), try XCTUnwrap(URL(dataRepresentation: Data("http://\(Self.npub).fips\(raw)".utf8), relativeTo: nil))] {
                XCTAssertEqual(FipsLinkPreview.site(for: url)?.absoluteString, "nvfips://\(Self.npub)\(asked)", raw)
                XCTAssertFalse(PrivateHostGuard.allows(url), raw)
            }
        }
        // A picture and a redirect with them stay on the site too.
        site.routes["/fips-directory"] = .html("<title>T</title><meta property=\"og:image\" content=\"http://\(Self.npub).fips/c|{d}.png\">")
        guard case .found(_, let picture?) = await reader().page(for: link()) else { return XCTFail("no preview") }
        XCTAssertEqual(picture.absoluteString, "nvfips://\(Self.npub)/c%7C%7Bd%7D.png")
    }

    func testTheGuardForOtherLinksStaysShut() {
        XCTAssertFalse(PrivateHostGuard.allows(link()))
        XCTAssertFalse(PrivateHostGuard.allows(URL(string: "http://[fd00::1]/")!))
    }

    // MARK: - What a read gives

    func testTitleTextAndPicture() async {
        site.routes["/fips-directory"] = .html(fullPage)
        site.routes["/cover.png"] = .init(type: "image/png", body: Data([1, 2, 3]))
        let r = reader()
        guard case .found(let meta, let picture?) = await r.page(for: link()) else { return XCTFail("no preview") }
        XCTAssertEqual(meta.title, "FIPS Directory & more")
        XCTAssertEqual(meta.description, "Sites on the mesh")
        XCTAssertNil(meta.imageURL, "nothing may load the picture by itself")
        let bytes = await r.picture(at: picture)
        XCTAssertEqual(bytes, Data([1, 2, 3]))
        XCTAssertEqual(site.paths, ["/fips-directory", "/cover.png"])
        let address = FipsNodeRouteLogic.fipsAddress(npub: Self.npub)!
        XCTAssertEqual(flags.asked, ["http://[\(address)]/fips-directory", "http://[\(address)]/cover.png"])
        for head in site.heads {
            let low = head.lowercased()
            XCTAssertTrue(low.contains("host: \(Self.npub).fips\r\n"))
            for secret in ["cookie:", "authorization:", "referer:", "nostr", "haven"] { XCTAssertFalse(low.contains(secret), secret) }
        }
    }

    func testAPictureOnAnotherHostOrPortIsNeverAsked() async {
        for image in ["http://\(Self.other).fips/x.png", "https://example.com/x.png", "http://127.0.0.1/x.png",
                      "http://\(Self.npub).fips:8080/x.png", "//example.com/x.png"] {
            site.routes["/fips-directory"] = .html(html("<title>T</title><meta property=\"og:image\" content=\"\(image)\">"))
            guard case .found(_, let picture) = await reader().page(for: link()) else { return XCTFail(image) }
            XCTAssertNil(picture, image)
        }
    }

    func testRedirectsStayOnTheSite() async {
        site.routes["/fips-directory"] = .init(status: 302, headers: ["Location": "/b"])
        site.routes["/b"] = .init(status: 301, headers: ["Location": "http://\(Self.npub).fips/c"])
        site.routes["/c"] = .html(html("<title>Moved</title>"))
        guard case .found(let meta, _) = await reader().page(for: link()) else { return XCTFail("same-site redirect") }
        XCTAssertEqual(meta.title, "Moved")
        XCTAssertEqual(meta.url, link(), "the card still opens the link in the note")

        for away in ["http://\(Self.other).fips/", "https://example.com/", "http://\(Self.npub).fips:8080/", "http://127.0.0.1:\(site.port)/c",
                     "http://site.fips/"] {
            site.routes["/fips-directory"] = .init(status: 302, headers: ["Location": away])
            let before = site.paths.count
            let page = await reader().page(for: link())
            XCTAssertEqual(page, .noPreview, away)
            XCTAssertEqual(site.paths.count, before + 1, away)
        }
        site.routes["/fips-directory"] = .init(status: 302, headers: ["Location": "/fips-directory"])
        let before = site.paths.count
        let loop = await reader().page(for: link())
        XCTAssertEqual(loop, .noPreview)
        XCTAssertEqual(site.paths.count, before + FipsLinkPreview.maxRedirects + 1)
    }

    func testAPictureThatRedirectsAwayIsNothing() async {
        site.routes["/cover.png"] = .init(status: 302, headers: ["Location": "https://example.com/x.png"])
        let bytes = await reader().picture(at: URL(string: "nvfips://\(Self.npub)/cover.png")!)
        XCTAssertNil(bytes)
        XCTAssertEqual(site.paths, ["/cover.png"])
    }

    func testNothingToShowIsNoPreview() async {
        let empty: [TestSite.Answer] = [.html(html("")), .html(html("<title>  </title>")), .init(status: 404, type: "text/html", body: Data(fullPage.utf8)),
                                        .init(type: "application/zip", body: Data(repeating: 0, count: 9))]
        for answer in empty {
            site.routes["/fips-directory"] = answer
            let page = await reader().page(for: link())
            XCTAssertEqual(page, .noPreview)
        }
    }

    // MARK: - Limits

    func testABigPageIsReadToItsLimitOnly() async {
        // The cut lands inside a two-byte letter.
        let head = "<html><head><title>Größe</title>"
        let pad = String(repeating: "é", count: 400_000)
        site.routes["/fips-directory"] = .html(head + (head.utf8.count % 2 == 0 ? "x" : "") + pad)
        guard case .found(let meta, _) = await reader().page(for: link()) else { return XCTFail("cut page") }
        XCTAssertEqual(meta.title, "Größe")
    }

    func testAPictureOverTheLimitIsNothing() async {
        let viewer = URL(string: "nvfips://\(Self.npub)/cover.png")!
        for declared in [true, false] {
            site.routes["/cover.png"] = .init(type: "image/png", body: Data(repeating: 1, count: FipsLinkPreview.maxPictureBytes + 1), declaresLength: declared)
            let bytes = await reader().picture(at: viewer)
            XCTAssertNil(bytes, "declared \(declared)")
        }
        site.routes["/cover.png"] = .init(type: "image/png", body: Data(repeating: 1, count: FipsLinkPreview.maxPictureBytes))
        let most = await reader().picture(at: viewer)
        XCTAssertEqual(most?.count, FipsLinkPreview.maxPictureBytes)
    }

    func testASilentOrDrippingSiteGivesUp() async {
        XCTAssertEqual(reader().quietTimeout, 10)
        XCTAssertEqual(reader().requestDeadline, 15)
        for answer in [TestSite.Answer(silent: true), .init(type: "text/html", drips: true)] {
            site.routes["/fips-directory"] = answer
            var r = reader()
            r.quietTimeout = answer.silent ? 0.5 : 10
            r.requestDeadline = 1.5
            let start = Date()
            let page = await r.page(for: link())
            XCTAssertEqual(page, .unreachable)
            XCTAssertLessThan(Date().timeIntervalSince(start), r.wholeDeadline + 1)
        }
    }

    // MARK: - Only through FIPS Node

    func testNodeOffAsksNothing() async {
        flags.block = "Turn on FIPS Node"
        let page = await reader().page(for: link())
        XCTAssertEqual(page, .nodeOff("Turn on FIPS Node"))
        XCTAssertEqual(flags.lookups, 0)
        XCTAssertEqual(site.paths, [])
    }

    func testAnAddressThatIsNotTheNpubsIsNeverDialled() async {
        for answers in [[], ["fd00::1"], ["2606:4700::1111"], [FipsNodeRouteLogic.fipsAddress(npub: Self.other)!]] {
            flags.answers = answers
            let r = reader(), url = link()
            let task = Task { await r.page(for: url) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            task.cancel()
            let page = await task.value
            XCTAssertEqual(page, .unreachable)
        }
        XCTAssertEqual(flags.asked, [])
        XCTAssertEqual(site.paths, [])
    }

    func testTheWordsForEachNodeState() async {
        let cases: [(FipsNodePresence, String?)] = [
            (.running, nil), (.notInstalled, "Turn on FIPS Node"), (.installedNotReady(.off), "Turn on FIPS Node"),
            (.installedNotReady(.stopped), "Turn on FIPS Node"), (.installedNotReady(.noTunnel), "FIPS Node is starting"),
            (.installedNotReady(.tooOld), "Update FIPS Node"), (.installedNotReady(.notYours("x")), "This isn't your FIPS Node"),
        ]
        for (presence, words) in cases {
            let got = await FipsLinkPreview.block(for: presence)
            XCTAssertEqual(got, words, "\(presence)")
        }
    }

    // MARK: - The tap

    private func store(picture: Bool = true) -> FipsPreviewStore {
        FipsPreviewStore(reader: reader(), wantsPicture: { picture }, decode: { _ in Image(systemName: "photo") })
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testDrawingACardReadsNothingAndATapReadsOnce() async {
        site.routes["/fips-directory"] = .html(fullPage)
        site.routes["/cover.png"] = .init(type: "image/png", body: Data([1]))
        let s = store(), url = link()
        for _ in 0..<5 { XCTAssertNil(s.state(of: url)) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(site.paths, [])
        XCTAssertEqual(flags.lookups, 0)

        s.load(url); s.load(url)
        await wait("picture") { if case .loaded(_, .some) = s.state(of: url) { return true }; return false }
        s.load(url)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(site.paths, ["/fips-directory", "/cover.png"], "one visit, kept")
    }

    func testAFailedCardCanBeTriedAgain() async {
        flags.block = "Turn on FIPS Node"
        let s = store(), url = link()
        s.load(url)
        await wait("off") { if case .nodeOff = s.state(of: url) { return true }; return false }
        flags.block = nil
        s.load(url)
        await wait("no tags") { if case .noPreview = s.state(of: url) { return true }; return false }
        site.routes["/fips-directory"] = .html(fullPage)
        s.load(url)
        await wait("loaded") { if case .loaded = s.state(of: url) { return true }; return false }
    }

    func testLowDataLoadsNoPicture() async {
        site.routes["/fips-directory"] = .html(fullPage)
        let s = store(picture: false), url = link()
        s.load(url)
        await wait("loaded") { if case .loaded = s.state(of: url) { return true }; return false }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(site.paths, ["/fips-directory"])
    }

    func testPreviewsOffFetchesNothingAndStopsOneUnderWay() async {
        let s = store(), url = link()
        flags.on = false
        s.load(url)
        XCTAssertNil(s.state(of: url))
        let page = await reader().page(for: url)
        XCTAssertEqual(page, .unreachable)
        XCTAssertEqual(flags.lookups, 0)

        flags.on = true
        site.routes["/fips-directory"] = .init(silent: true)
        s.load(url)
        await wait("asked") { !site.paths.isEmpty }
        flags.on = false
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        await wait("stopped") { s.state(of: url) == nil }
        await wait("connection closed") { site.closed > 0 }
    }

    func testTheOldestPreviewsGoFirst() async {
        flags.block = "x"
        let s = store()
        for i in 0...FipsPreviewStore.maxKept {
            s.load(link("/\(i)"))
            await wait("\(i)") { if case .nodeOff = s.state(of: link("/\(i)")) { return true }; return false }
        }
        XCTAssertNil(s.state(of: link("/0")))
        XCTAssertNotNil(s.state(of: link("/1")))
    }

    // MARK: - Wiring

    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
    }

    func testOnlyTheCardsButtonLoads() throws {
        var callers: [String] = []
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        for case let file as URL in walker where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("FipsPreviewStore") || text.contains("FipsLinkPreview") { callers.append(file.lastPathComponent) }
        }
        XCTAssertEqual(callers.sorted(), ["FipsLinkCard.swift", "FipsLinkPreview.swift", "FipsPreviewStore+Live.swift",
                                          "FipsPreviewStore.swift", "GroupPageLinksSection.swift", "LinkPreviewCard.swift"])
        // The group page asks only whether a link is a .fips site, and then asks nothing of it.
        let links = try String(contentsOf: app.appendingPathComponent("Views/Groups/GroupPageLinksSection.swift"), encoding: .utf8)
        XCTAssertFalse(links.contains("FipsPreviewStore"))
        XCTAssertTrue(links.contains("guard loadPreviews, FipsLinkPreview.site(for: link.url) == nil else"))
        let card = try String(contentsOf: app.appendingPathComponent("Views/Components/FipsLinkCard.swift"), encoding: .utf8)
        XCTAssertEqual(card.components(separatedBy: "store.load(").count - 1, 1)
        XCTAssertTrue(card.contains("Button { store.load(url) } label:"))
        for auto in [".task", ".onAppear", ".onChange", ".onReceive"] { XCTAssertFalse(card.contains(auto), auto) }
        let link = try String(contentsOf: app.appendingPathComponent("Views/Components/LinkPreviewCard.swift"), encoding: .utf8)
        XCTAssertTrue(link.contains("else if loadPreviews, FipsLinkPreview.site(for: url) != nil {"))
    }
}

/// A plain HTTP server on this machine that keeps every request's head.
private final class TestSite: @unchecked Sendable {
    struct Answer {
        var status = 200
        var type = "text/plain"
        var headers: [String: String] = [:]
        var body = Data()
        var declaresLength = true
        /// Takes the request and never answers.
        var silent = false
        /// Sends a byte every 0.1 s, for good.
        var drips = false

        static func html(_ text: String) -> Answer { Answer(type: "text/html; charset=utf-8", body: Data(text.utf8)) }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "TestSite")
    private let lock = NSLock()
    private var _routes: [String: Answer] = [:]
    private var _heads: [String] = []
    private var _closed = 0
    private(set) var port: UInt16 = 0

    var routes: [String: Answer] {
        get { lock.withLock { _routes } }
        set { lock.withLock { _routes = newValue } }
    }
    var heads: [String] { lock.withLock { _heads } }
    var closed: Int { lock.withLock { _closed } }
    var paths: [String] { heads.map { String($0.split(separator: " ")[1]) } }

    init() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: queue)
        }
        port = listener.port!.rawValue
    }

    func stop() { listener.cancel() }

    private func drip(_ c: NWConnection) {
        c.send(content: Data("x".utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else { return c.cancel() }
            self.queue.asyncAfter(deadline: .now() + 0.1) { self.drip(c) }
        })
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { return c.cancel() }
            let head = String(decoding: data, as: UTF8.self)
            let path = String(head.split(separator: " ")[1])
            let answer = self.lock.withLock { () -> Answer in
                self._heads.append(head)
                return self._routes[path] ?? Answer(status: 404)
            }
            guard !answer.silent else {
                return c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                    self.lock.withLock { self._closed += 1 }
                    c.cancel()
                }
            }
            var out = "HTTP/1.1 \(answer.status) X\r\nContent-Type: \(answer.type)\r\nConnection: close\r\n"
            if answer.declaresLength, !answer.drips { out += "Content-Length: \(answer.body.count)\r\n" }
            if answer.drips {
                c.send(content: Data((out + "\r\n").utf8), completion: .contentProcessed { _ in })
                return self.drip(c)
            }
            for (k, v) in answer.headers { out += "\(k): \(v)\r\n" }
            c.send(content: Data((out + "\r\n").utf8) + answer.body, contentContext: .finalMessage, isComplete: true,
                   completion: .contentProcessed { _ in })
        }
    }
}
