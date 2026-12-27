import XCTest
@testable import MediaLogic

/// Hosting an nsite from the Mac over FIPS (NsiteHostLogic).
final class NsiteHostLogicTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    func testLinkIsHttpOnTheNodeKey() {
        XCTAssertEqual(NsiteHostLogic.link(nodeNpub: "npub1abc0def9xyz", port: 8080), "http://npub1abc0def9xyz.fips:8080/")
        XCTAssertEqual(NsiteHostLogic.link(nodeNpub: "npub1abc0def9xyz", port: 12001), "http://npub1abc0def9xyz.fips:12001/")
        XCTAssertNil(NsiteHostLogic.link(nodeNpub: "nsec1abc0def9xyz", port: 8080))
        XCTAssertNil(NsiteHostLogic.link(nodeNpub: "npub1abc/../x", port: 8080))
    }

    // A real pair.
    private let npub = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private let address = "fd33:1e92:fecc:90ef:1c96:ae8c:463a:fe6e"

    /// Without a node nothing starts and no link is shown.
    func testNodeFromStatusNeedsTheAddressOfItsOwnNpub() {
        func node(_ npub: String, _ address: String) -> String? {
            let reply = #"{"op":"status","ok":"status","npub":"\#(npub)","address":"\#(address)"}"#
            return NsiteHostLogic.node(fromStatusReply: Data(reply.utf8))?.address
        }
        XCTAssertNotNil(node(npub, address))
        XCTAssertNotNil(node(npub, address.uppercased()))
        XCTAssertNil(node(npub, "fd32::1"), "another node's address")
        XCTAssertNil(node("npub1x", address), "not an npub")
    }

    func testNodeFromStatusNeedsAMeshAddress() {
        let ok = #"{"op":"status","ok":"status","npub":"\#(npub)","address":"\#(address)","run_id":"ab"}"#
        XCTAssertEqual(NsiteHostLogic.node(fromStatusReply: Data(ok.utf8))?.address, address)
        let noAddr = #"{"op":"status","ok":"status","npub":"\#(npub)"}"#
        XCTAssertNil(NsiteHostLogic.node(fromStatusReply: Data(noAddr.utf8)))
        XCTAssertNil(NsiteHostLogic.node(fromStatusReply: nil))
    }

    /// NIP-5A's own example: sorted "<hash> <path>\n" lines, any tag order.
    func testAggregateHashIsOrderFreeAndMatchesTheSpecRecipe() {
        let one = [NsiteHostLogic.SiteFile(path: "/index.html", sha256: a, size: 1),
                   NsiteHostLogic.SiteFile(path: "/x.css", sha256: b, size: 1)]
        XCTAssertEqual(NsiteHostLogic.aggregateHash(one), NsiteHostLogic.aggregateHash(one.reversed()))
        // printf 'aaa… /index.html\nbbb… /x.css\n' | shasum -a 256
        XCTAssertEqual(NsiteHostLogic.aggregateHash(one),
                       "5ce9043ce21131e9784f179b0933a46ef4975caa595fa0a10b8da4aea1b1e9e6")
    }

    func testRootManifestTagsRoundTripAndCarryNoDTag() {
        let files = [NsiteHostLogic.SiteFile(path: "/x.css", sha256: b, size: 1),
                     NsiteHostLogic.SiteFile(path: "/index.html", sha256: a, size: 1)]
        let tags = NsiteHostLogic.manifestTags(files, d: "", title: nil)
        XCTAssertEqual(tags.first, ["path", "/index.html", a])
        XCTAssertFalse(tags.contains { $0.first == "d" }, "15128 is the root site: no d tag")
        XCTAssertEqual(tags.first { $0.first == "x" }?.last, "aggregate")
        XCTAssertEqual(NsiteHostLogic.pathMap(fromTags: tags), ["/index.html": a, "/x.css": b])
        XCTAssertEqual(NsiteHostLogic.pathMap(fromTags: [["path", "rel.html", a], ["path", "/y", "zz"]]), [:])
    }

    func testCandidatesFollowGatewayRulesAndRefuseEscapes() {
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/"), ["/index.html"])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/?q=1"), ["/index.html"])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/docs/"), ["/docs/index.html"])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/about"), ["/about", "/about/index.html", "/about.html"])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/diagrams/a%20b.svg"), ["/diagrams/a b.svg"])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/../etc/passwd"), [])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "/%2e%2e/x"), [])
        XCTAssertEqual(NsiteHostLogic.candidates(for: "http://evil/"), [])
    }

    func testRouteGoesThroughTheManifestWith404Page() {
        let m = ["/index.html": a, "/404.html": b]
        let get = { (p: String) in Data("GET \(p) HTTP/1.1\r\nHost: x".utf8) }
        XCTAssertEqual(NsiteHostLogic.route(get("/"), manifest: m),
                       .blob(sha256: a, status: 200, contentType: "text/html; charset=utf-8", withBody: true))
        XCTAssertEqual(NsiteHostLogic.route(get("/nope"), manifest: m),
                       .blob(sha256: b, status: 404, contentType: "text/html; charset=utf-8", withBody: true))
        if case .plain(404, _, _, _) = NsiteHostLogic.route(get("/nope"), manifest: ["/index.html": a]) {} else {
            XCTFail("no 404 page: plain 404")
        }
        if case .blob(_, 200, _, false) = NsiteHostLogic.route(Data("HEAD / HTTP/1.1".utf8), manifest: m) {} else {
            XCTFail("HEAD has no body")
        }
        if case .plain(405, _, _, _) = NsiteHostLogic.route(Data("POST / HTTP/1.1".utf8), manifest: m) {} else {
            XCTFail("only GET/HEAD")
        }
        if case .plain(400, _, _, _) = NsiteHostLogic.route(Data("garbage".utf8), manifest: m) {} else {
            XCTFail("bad request line")
        }
    }

    func testScanHashesFilesSkipsHiddenAndFindsZipRoot() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let site = tmp.appendingPathComponent("mysite")
        try fm.createDirectory(at: site.appendingPathComponent("css"), withIntermediateDirectories: true)
        try fm.createDirectory(at: site.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: site.appendingPathComponent("index.html"))
        try Data("x".utf8).write(to: site.appendingPathComponent("css/a.css"))
        try Data("s".utf8).write(to: site.appendingPathComponent(".git/config"))
        try Data("d".utf8).write(to: site.appendingPathComponent(".DS_Store"))
        defer { try? fm.removeItem(at: tmp) }

        XCTAssertEqual(NsiteHostLogic.siteRoot(in: tmp)?.lastPathComponent, "mysite", "zip with one top folder")
        let files = NsiteHostLogic.scan(root: site).map(\.file)
        XCTAssertEqual(files.map(\.path), ["/css/a.css", "/index.html"])
        // sha256("hi")
        XCTAssertEqual(files.last?.sha256, "8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4")
    }
}

/// A removed site goes on every device, and only the owner can do that.
final class NsiteDeletesTests: XCTestCase {
    private let me = String(repeating: "1", count: 64), other = String(repeating: "2", count: 64)
    private func version(_ id: String, _ at: Int64) -> NsiteVersion { .init(id: id, createdAt: at, paths: ["/index.html": "x"]) }

    private func request(_ d: String, ids: [String], at: Int64, by signer: String, kind: Int = 5) -> NsiteDeletes {
        var out = NsiteDeletes()
        out.add(kind: kind, pubkey: signer, createdAt: at, tags: NsiteDeletes.tags(account: me, d: d, ids: ids), account: me)
        return out
    }

    func testTagsNameTheAddressAndTheVersions() {
        XCTAssertEqual(NsiteDeletes.tags(account: me, d: "blog", ids: ["v1", "v1", "v2"]),
                       [["e", "v1"], ["e", "v2"], ["a", "35128:\(me):blog"], ["k", "35128"]])
        XCTAssertEqual(NsiteDeletes.tags(account: me, d: "", ids: []), [["a", "15128:\(me):"], ["k", "15128"]])
    }

    func testADeleteCoversTheVersionsThereWereAndNotALaterOne() {
        let gone = request("blog", ids: ["v2"], at: 100, by: me)
        XCTAssertTrue(gone.covers(account: me, d: "blog", version: version("v1", 90)), "an older version on another device")
        XCTAssertTrue(gone.covers(account: me, d: "blog", version: version("v3", 100)))
        XCTAssertTrue(gone.covers(account: me, d: "blog", version: version("v2", 500)), "named by id")
        XCTAssertFalse(gone.covers(account: me, d: "blog", version: version("v4", 101)), "published again")
        XCTAssertFalse(gone.covers(account: me, d: "shop", version: version("v5", 90)), "another site")
        XCTAssertTrue(request("", ids: [], at: 100, by: me).covers(account: me, d: "", version: version("r", 90)))
    }

    func testOnlyTheOwnersOwnRequestCounts() {
        XCTAssertEqual(request("blog", ids: ["v1"], at: 100, by: other), NsiteDeletes())
        XCTAssertEqual(request("blog", ids: ["v1"], at: 100, by: me, kind: 1), NsiteDeletes())
    }

    func testTheBookKeepsThePortAndDoesNotOfferADeletedRootBack() throws {
        var book = NsiteBook()
        let root = try XCTUnwrap(book.add(account: me, d: "", name: "My site", version: version("r", 1), bytes: 0))
        book.remove(root.key)
        XCTAssertTrue(book.canPutBack(root.key))
        book.add(account: me, d: "", name: "My site", version: version("r", 1), bytes: 0)
        book.delete(root.key)
        XCTAssertNil(book.site(root.key))
        XCTAssertFalse(book.canPutBack(root.key))
        XCTAssertEqual(book.add(account: me, d: "", name: "New", version: version("n", 9), bytes: 0)?.port, root.port)
        XCTAssertEqual(book.deleted, [])
    }

    func testAListSavedBeforeDeletesStillLoads() throws {
        let old = #"{"sites":[],"ports":{"k":8080},"removed":{},"startWithApp":true}"#
        let book = try JSONDecoder().decode(NsiteBook.self, from: Data(old.utf8))
        XCTAssertEqual(book.ports, ["k": 8080])
        XCTAssertNil(book.deleted)
    }
}

/// Hosting is for remote signers only (Logen 2026-12-20).
final class NsiteHostSignerGateTests: XCTestCase {
    func testOnlyANip46AccountMayHost() {
        XCTAssertTrue(NsiteHostLogic.mayHost(signingMode: "nip46"))
        for mode in ["local", "", "nsec", "NIP46", "amber"] {
            XCTAssertFalse(NsiteHostLogic.mayHost(signingMode: mode), mode)
        }
    }
}

final class NsiteHostBridgeTests: XCTestCase {
    func testListenRequestAndReplies() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(NsiteHostLogic.listenRequest("listen", port: 12002).utf8)) as? [String: Any])
        XCTAssertEqual(o["op"] as? String, "listen")
        XCTAssertEqual(o["port"] as? Int, 12002)
        let ok = Data(#"{"ok":"listening","op":"listen","port":12002,"v":1}"#.utf8)
        XCTAssertEqual(NsiteHostLogic.listenReply(ok, op: "listen", port: 12002), .ok)
        let no = Data(#"{"error":"permission_denied","message":"addr_in_use","op":"listen","port":12002,"v":1}"#.utf8)
        XCTAssertEqual(NsiteHostLogic.listenReply(no, op: "listen", port: 12002), .refused("permission_denied: addr_in_use"))
        XCTAssertEqual(NsiteHostLogic.listenReply(nil, op: "listen", port: 12002), .none)
        XCTAssertEqual(NsiteHostLogic.listenReply(ok, op: "unlisten", port: 12002), .none)
        XCTAssertEqual(NsiteHostLogic.listenReply(ok, op: "listen", port: 12001), .none, "another site's port")
    }
}

/// The iPhone's site row (NsitePhoneHost): which blobs to look for, and its line.
final class NsiteHostPhoneTests: XCTestCase {
    func testBlobsAreDistinctAndSorted() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        XCTAssertEqual(NsiteHostLogic.blobs(of: ["/x": b, "/index.html": a, "/y": b]), [a, b])
        XCTAssertEqual(NsiteHostLogic.blobs(of: [:]), [])
    }

    func testPhoneFilesLine() {
        XCTAssertEqual(NsiteHostLogic.phoneFilesLine(onPhone: 9, total: 9), "All 9 of its files are on this phone.")
        XCTAssertEqual(NsiteHostLogic.phoneFilesLine(onPhone: 1, total: 1), "Its 1 file is on this phone.")
        XCTAssertEqual(NsiteHostLogic.phoneFilesLine(onPhone: 7, total: 9),
                       "7 of 9 files are on this phone. The rest show as not found until they sync.")
        XCTAssertEqual(NsiteHostLogic.phoneFilesLine(onPhone: 0, total: 0), "Your site has no files.")
    }
}
