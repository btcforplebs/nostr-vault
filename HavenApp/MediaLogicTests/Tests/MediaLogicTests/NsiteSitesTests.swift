import XCTest
@testable import MediaLogic

private let shaA = String(repeating: "a", count: 64), shaB = String(repeating: "b", count: 64)
private let me = String(repeating: "1", count: 64), other = String(repeating: "2", count: 64)

private func ver(_ id: String, _ at: Int = 1, _ paths: [String: String] = ["/index.html": shaA]) -> NsiteVersion {
    NsiteVersion(id: id, createdAt: at, paths: paths)
}

/// Ports, the saved list, and what the app opens with.
final class NsiteBookTests: XCTestCase {
    private func book(_ names: [String]) -> NsiteBook {
        var b = NsiteBook()
        for n in names { b.add(account: me, d: n, name: n, version: ver(n), bytes: 1) }
        return b
    }

    func testRootKeeps8080AndNamedSitesCountUpFrom12001() {
        XCTAssertEqual(book(["", "blog", "shop"]).sites.map(\.port), [8080, 12001, 12002])
        XCTAssertEqual(book(["blog", ""]).sites.map(\.port), [12001, 8080])
    }

    func testAPortNeverGoesToAnotherSite() {
        var b = book(["", "blog", "shop"])
        b.remove(NsiteBook.key(account: me, d: "shop"))
        b.remove(NsiteBook.key(account: me, d: "blog"))
        XCTAssertEqual(b.add(account: me, d: "new", name: "New", version: ver("n"), bytes: 1)?.port, 12003)
        XCTAssertEqual(b.add(account: me, d: "blog", name: "Blog", version: ver("b"), bytes: 1)?.port, 12001, "its own port again")
        b.remove(NsiteBook.key(account: me, d: ""))
        XCTAssertEqual(b.add(account: other, d: "", name: "Theirs", version: ver("o"), bytes: 1)?.port, 12004,
                       "another account's root doesn't take over the 8080 link")
        XCTAssertEqual(Set(b.ports.values).count, b.ports.count)
    }

    func testNoPortLeftAndNoDoubles() throws {
        let full = #"{"sites":[],"ports":{"x:y":16383},"removedRoots":[],"startWithApp":false}"#
        var b = try JSONDecoder().decode(NsiteBook.self, from: Data(full.utf8))
        XCTAssertNil(b.add(account: me, d: "blog", name: "Blog", version: ver("b"), bytes: 1))
        XCTAssertTrue(b.sites.isEmpty)
        var c = book(["blog"])
        XCTAssertNil(c.add(account: me, d: "blog", name: "Again", version: ver("z"), bytes: 1))
        XCTAssertEqual(c.sites.map(\.name), ["blog"])
    }

    func testRenameKeepsTheLink() {
        var b = book(["blog"])
        let was = b.sites[0]
        b.rename(was.key, to: "Diary")
        XCTAssertEqual(b.sites[0].name, "Diary")
        XCTAssertEqual([b.sites[0].d, "\(b.sites[0].port)"], [was.d, "\(was.port)"])
    }

    func testRemovedRootStaysOffUntilPutBack() {
        var b = book([""])
        let key = b.sites[0].key
        b.remove(key)
        XCTAssertEqual(b.removedRoots, [key])
        b.allowRoot(key)
        XCTAssertEqual(b.add(account: me, d: "", name: "My site", version: ver("r"), bytes: 1)?.port, 8080)
        XCTAssertEqual(b.removedRoots, [])
    }

    func testSaveAndRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = NsiteBookFile(url: dir.appendingPathComponent("sites.json"))
        XCTAssertEqual(try file.load(), NsiteBook(), "no file yet")
        var b = book(["", "blog"])
        b.set(b.sites[1].key, on: true)
        b.startWithApp = true
        try file.save(b)
        let back = try file.load()
        XCTAssertEqual(back, b)
        XCTAssertEqual(back.sites.map(\.port), [8080, 12001])
        XCTAssertEqual(back.sites.map(\.on), [false, true])
        // A broken list is reported, not taken for an empty one that hands ports out again.
        try Data("{".utf8).write(to: file.url)
        XCTAssertThrowsError(try file.load())
    }

    func testNothingStartsWithTheAppUnlessAsked() {
        var b = book(["", "blog", "shop"])
        b.set(b.sites[1].key, on: true)
        XCTAssertFalse(b.startWithApp, "off by default")
        XCTAssertEqual(b.toStart, [])
        b.startWithApp = true
        XCTAssertEqual(b.toStart.map(\.d), ["blog"], "only what was on")
        var many = book((1...9).map { "s\($0)" })
        for s in many.sites { many.set(s.key, on: true) }
        many.startWithApp = true
        XCTAssertEqual(many.toStart.count, NsiteHostLogic.maxOn)
    }
}

/// Names, manifests and versions.
final class NsiteManifestTests: XCTestCase {
    func testNameToSiteID() {
        XCTAssertEqual(NsiteHostLogic.siteID(fromName: "My Blog"), "my-blog")
        XCTAssertEqual(NsiteHostLogic.siteID(fromName: "  Café & Bar!  "), "cafe-bar")
        XCTAssertEqual(NsiteHostLogic.siteID(fromName: "twelve chars and more"), "twelve-chars", "13 at most, no - at the end")
        XCTAssertNil(NsiteHostLogic.siteID(fromName: "🐝 --"))
    }

    func testNamedManifestCarriesItsDAndTitle() throws {
        let files = [NsiteHostLogic.SiteFile(path: "/index.html", sha256: shaA, size: 1)]
        let tags = NsiteHostLogic.manifestTags(files, d: "blog", title: "My Blog")
        XCTAssertEqual(tags.first, ["d", "blog"])
        let m = try XCTUnwrap(NsiteHostLogic.manifest(id: "x", kind: NsiteHostLogic.kind(forSite: "blog"), createdAt: 5, tags: tags))
        XCTAssertEqual(m, .init(d: "blog", title: "My Blog", version: ver("x", 5)))
        XCTAssertEqual(NsiteHostLogic.kind(forSite: "blog"), 35128)
        XCTAssertEqual(NsiteHostLogic.kind(forSite: ""), 15128)
    }

    func testWhatIsNotASite() {
        let path = ["path", "/index.html", shaA]
        XCTAssertNil(NsiteHostLogic.manifest(id: "x", kind: 35128, createdAt: 1, tags: [path]), "named without d")
        XCTAssertNil(NsiteHostLogic.manifest(id: "x", kind: 15128, createdAt: 1, tags: [["d", "a"], path]), "root with d")
        XCTAssertNil(NsiteHostLogic.manifest(id: "x", kind: 1, createdAt: 1, tags: [path]))
        XCTAssertNil(NsiteHostLogic.manifest(id: "x", kind: 15128, createdAt: 1, tags: []), "no files")
    }

    func testNewestPerSiteRootFirst() {
        let all = [("b", 1, "old"), ("", 3, "r"), ("b", 2, "new"), ("a", 1, "zz"), ("a", 1, "aa")]
            .map { NsiteHostLogic.Manifest(d: $0.0, title: nil, version: ver($0.2, $0.1)) }
        XCTAssertEqual(NsiteHostLogic.newest(all).map(\.version.id), ["r", "aa", "new"], "a tie goes to the lower id")
    }

    func testChangesLine() {
        let old = ["/a": shaA, "/b": shaA, "/c": shaA], next = ["/a": shaA, "/b": shaB, "/d": shaB]
        XCTAssertEqual(NsiteHostLogic.Changes(from: old, to: next).line, "1 changed, 1 new, 1 removed")
        XCTAssertTrue(NsiteHostLogic.Changes(from: old, to: old).isEmpty)
    }

    func testPhoneSwitchesOnlyWithEveryFile() {
        let old = ver("old", 1), new = ver("new", 2, ["/index.html": shaA, "/x": shaB])
        XCTAssertEqual(NsiteHostLogic.phoneVersion(serving: old, newest: new, held: [shaA]), old)
        XCTAssertEqual(NsiteHostLogic.phoneVersion(serving: old, newest: new, held: [shaA, shaB]), new)
        XCTAssertEqual(NsiteHostLogic.phoneVersion(serving: new, newest: old, held: [shaA, shaB]), new, "never back to an older one")
    }
}

/// Real servers on 127.0.0.1 with a stand-in for FIPS Node.
@MainActor
final class NsiteRunnerTests: XCTestCase {
    private let node = (npub: "npub1testnode000", address: "127.0.0.1")
    private var dir: URL!
    private var asked: [String] = []
    private var reply: (UInt16) -> NsiteHostLogic.ListenReply = { _ in .ok }
    private var states: [String: NsiteRunner.State] = [:]
    private var runner: NsiteRunner!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: dir.appendingPathComponent(shaA))
        try Data("two".utf8).write(to: dir.appendingPathComponent(shaB))
        let dir = dir!
        runner = NsiteRunner(
            listen: { port in await MainActor.run { self.asked.append("listen \(port)"); return self.reply(port) } },
            unlisten: { port in await MainActor.run { self.asked.append("unlisten \(port)") } },
            blob: { dir.appendingPathComponent($0) },
            onChange: { self.states = $0 })
    }

    override func tearDown() async throws {
        runner.serve([], node: node)
        await runner.settle()
        try? FileManager.default.removeItem(at: dir)
    }

    /// Two sites on high ports, so a site hosted on this Mac isn't in the way.
    private func sites() throws -> [NsiteSite] {
        let start = #"{"sites":[],"ports":{"x:y":\#(UInt16.random(in: 15000...16000))},"removedRoots":[],"startWithApp":true}"#
        var b = try JSONDecoder().decode(NsiteBook.self, from: Data(start.utf8))
        b.add(account: me, d: "one", name: "One", version: ver("1"), bytes: 3)
        b.add(account: me, d: "two", name: "Two", version: ver("2", 1, ["/index.html": shaB]), bytes: 3)
        for s in b.sites { b.set(s.key, on: true) }
        return b.toStart
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(done(), what)
    }

    private func up(_ s: NsiteSite) -> Bool { if case .hosting = states[s.key] { return true }; return false }

    private func get(_ port: UInt16) async throws -> String {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!, cachePolicy: .reloadIgnoringLocalCacheData)
        req.timeoutInterval = 5
        return String(decoding: try await URLSession.shared.data(for: req).0, as: UTF8.self)
    }

    private struct Declined: Error {}

    func testSavedSitesComeUpEachOnItsOwnPort() async throws {
        let s = try sites()
        runner.serve(s, node: node)
        await wait("both up") { s.allSatisfy(up) }
        XCTAssertEqual(states[s[1].key], .hosting(link: "http://npub1testnode000.fips:\(s[1].port)/"))
        let one = try await get(s[0].port), two = try await get(s[1].port)
        XCTAssertEqual([one, two], ["one", "two"])
        XCTAssertEqual(asked.sorted(), s.map { "listen \($0.port)" }.sorted())
    }

    func testEachListenIsRenewedAndAStopShutsOnlyItsOwnPort() async throws {
        let s = try sites()
        runner.serve(s, node: node)
        await wait("both up") { s.allSatisfy(up) }
        asked = []
        runner.serve(s, node: node)
        await runner.settle()
        XCTAssertEqual(asked, [], "not due yet")
        runner.serve(s, node: node, now: Date().addingTimeInterval(NsiteRunner.renewEvery + 1))
        await runner.settle()
        XCTAssertEqual(asked, s.map { "listen \($0.port)" })
        asked = []
        runner.stop(s[0].key)
        await runner.settle()
        XCTAssertEqual(asked, ["unlisten \(s[0].port)"])
        XCTAssertNil(states[s[0].key])
        let two = try await get(s[1].port)
        XCTAssertEqual(two, "two")
    }

    func testARefusedPortTakesDownOnlyThatSiteAndIsTriedAgain() async throws {
        let s = try sites()
        reply = { $0 == s[0].port ? .refused("addr_in_use") : .ok }
        runner.serve(s, node: node)
        await wait("one down, one up") { if case .down = states[s[0].key] { return up(s[1]) }; return false }
        reply = { _ in .ok }
        runner.serve(s, node: node)
        await wait("back") { s.allSatisfy(up) }
    }

    func testNodeGoneSaysWhyAndComesBack() async throws {
        let s = try sites()
        runner.serve(s, node: node)
        await wait("up") { s.allSatisfy(up) }
        runner.stopAll(s.map(\.key), why: "gone", nodeGone: true)
        XCTAssertEqual(states[s[0].key], .down("gone"))
        runner.serve(s, node: node)
        await wait("back") { s.allSatisfy(up) }
    }

    /// Off and on again at once: the new server waits for the old one's port.
    func testQuickOffAndOnNeverGoesDown() async throws {
        let s = try sites()
        var wentDown = false
        for _ in 0..<15 {
            runner.serve(s, node: node)
            await wait("up") {
                if case .down = states[s[0].key] { wentDown = true }
                return wentDown || s.allSatisfy(up)
            }
            runner.stop(s[0].key)
        }
        XCTAssertFalse(wentDown)
    }

    func testADeclinedSignatureLeavesTheSiteUpUntouched() async throws {
        let s = try sites()
        runner.serve(s, node: node)
        await wait("up") { s.allSatisfy(up) }
        var saved = false
        do {
            try await NsiteHostLogic.update(sign: { throw Declined() }, save: { _ in saved = true },
                                            swap: { self.runner.swap(s[0].key, paths: $0.paths) })
            XCTFail("a declined signature must throw")
        } catch { XCTAssertTrue(error is Declined) }
        XCTAssertFalse(saved)
        let one = try await get(s[0].port)
        XCTAssertEqual(one, "one")
        XCTAssertTrue(up(s[0]))
    }

    func testASignedUpdateSwapsWithThePortOpenAllAlong() async throws {
        let s = try sites()
        runner.serve(s, node: node)
        await wait("up") { s.allSatisfy(up) }
        asked = []
        var order: [String] = []
        try await NsiteHostLogic.update(
            sign: {
                let during = try await self.get(s[0].port)
                order.append("sign, serving \(during)")
                return ver("next", 2, ["/index.html": shaB])
            },
            save: { _ in order.append("save") },
            swap: { order.append("swap"); self.runner.swap(s[0].key, paths: $0.paths) })
        XCTAssertEqual(order, ["sign, serving one", "save", "swap"])
        let after = try await get(s[0].port)
        XCTAssertEqual(after, "two")
        XCTAssertEqual(asked, [], "no stop, no new listen")
    }
}

/// The app side can't be built here, so this reads its source.
final class NsiteHostWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func body(_ src: String, from start: String) throws -> Substring {
        let rest = src[try XCTUnwrap(src.range(of: start), start).upperBound...]
        return rest[..<(try XCTUnwrap(rest.range(of: "\n    }\n"))).lowerBound]
    }

    /// Opening the app starts what `toStart` gives (nothing with the setting
    /// off), and the one call that asks for a signature is behind the
    /// preview's button.
    func testOpeningTheAppNeverAsksForASignature() throws {
        let mac = try source("HavenApp/Services/NsiteHost/NsiteHost.swift")
        let phone = try source("HavenApp/Services/NsiteHost/NsitePhoneHost.swift")
        for src in [mac, phone] {
            let start = try body(src, from: "private func startSaved() {")
            XCTAssertTrue(start.contains("let start = book.toStart\n        guard !start.isEmpty else { return }"))
            XCTAssertFalse(start.contains("ublish"))
        }
        XCTAssertFalse(phone.contains("NsiteManifestPublisher"))
        XCTAssertEqual(mac.components(separatedBy: "NsiteManifestPublisher.publish(").count, 2, "one place signs")
        XCTAssertEqual(mac.components(separatedBy: "try await publish(").count, 2, "and one tap leads there")
        XCTAssertTrue(try body(mac, from: "func publish(name: String) {").contains("try await publish("))
        XCTAssertFalse(try body(mac, from: "private func look() {").contains("publish"))
        XCTAssertTrue(try source("HavenApp/App/AppDelegate.swift").contains("        NsiteHost.appOpened()\n"))
        XCTAssertTrue(try source("HavenApp-iOS/AppDelegate.swift").contains("        NsitePhoneHost.appOpened()\n"))
    }

    /// Nothing in hosting deletes a file from the Vault.
    func testHostingDeletesNoBlobs() throws {
        for f in ["NsiteHost", "NsitePhoneHost", "NsiteNodeBridge", "NsiteServer", "NsiteHostLogic"] {
            let src = try source("HavenApp/Services/NsiteHost/\(f).swift")
            XCTAssertNil(src.range(of: #"deleteBlob|deleteFrom|"DELETE""#, options: .regularExpression), f)
        }
    }
}
