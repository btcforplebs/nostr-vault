import Network
import XCTest
@testable import MediaLogic

/// The loopback way to a vault on Archy, against a stub vault on 127.0.0.1.
final class ArchyVaultRouteTests: XCTestCase {
    let link = ArchyVaultLink(nodeNpub: ArchyVaultTests.npub("44"), port: 18181, vaultID: ArchyVaultTests.npub("11"),
                              ownerNpub: ArchyVaultTests.npub("55"))!
    private let tok = "00112233445566778899aabbccddeeff"

    // MARK: The head

    private func head(_ text: String) -> FipsNodeStreamLogic.VaultHead? {
        FipsNodeStreamLogic.vaultRewrite(head: Data(text.utf8), token: tok)
    }

    func testRewrite() throws {
        let v = try XCTUnwrap(head("PUT /\(tok)/upload?a=1 HTTP/1.1\r\nHost: 127.0.0.1:5\r\nConnection: keep-alive\r\nContent-Length: 12\r\n\r\n"))
        XCTAssertEqual(String(decoding: v.head, as: UTF8.self),
                       "PUT /upload?a=1 HTTP/1.1\r\nHost: 127.0.0.1:5\r\nContent-Length: 12\r\nConnection: close\r\n\r\n")
        XCTAssertEqual(v.body, 12)
        XCTAssertEqual(head("GET /\(tok)/x HTTP/1.1\r\n\r\n")?.body, 0)
        for bad in ["GET /x HTTP/1.1\r\n\r\n", "GET /\(tok) HTTP/1.1\r\n\r\n", "GET /\(tok)x/ HTTP/1.1\r\n\r\n",
                    "CONNECT /\(tok)/x HTTP/1.1\r\n\r\n", "GET /\(tok)/x HTTP/1.0\r\n\r\n",
                    "PUT /\(tok)/x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n",
                    "PUT /\(tok)/x HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n",
                    "PUT /\(tok)/x HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
                    "GET /\(tok)/x HTTP/1.1\r\nA: b\nContent-Length: 5\r\n\r\n"] {
            XCTAssertNil(head(bad), bad)
        }
    }

    // MARK: End to end

    private func route(_ vault: StubVault, onMesh: Bool = true) -> ArchyVaultRoute {
        ArchyVaultRoute { _ in .direct(host: "127.0.0.1", port: vault.port, onMesh: { _ in onMesh }) }
    }

    func testCarriesRequestsAndLargeBodiesBothWays() async throws {
        let vault = try StubVault()
        let r = route(vault)
        defer { r.release(vaultID: link.vaultID) }
        let base = try XCTUnwrap(r.base(for: link))
        XCTAssertEqual(base.host, "127.0.0.1")
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        for _ in 0..<2 {
            var request = URLRequest(url: base.appendingPathComponent("upload"))
            request.httpMethod = "PUT"
            let (data, _) = try await URLSession(configuration: .ephemeral).upload(for: request, from: big)
            XCTAssertEqual(data, big, "echoed whole")
        }
        XCTAssertEqual(vault.heads.map { $0.components(separatedBy: "\r\n")[0] }, ["PUT /upload HTTP/1.1", "PUT /upload HTTP/1.1"])
        let token = base.lastPathComponent
        XCTAssertFalse(vault.heads.contains { $0.contains(token) }, "the loopback token stays here")
    }

    /// Left by the home network: dropped before a byte goes out.
    func testNothingIsSentOffTheMesh() async throws {
        let vault = try StubVault()
        let r = route(vault, onMesh: false)
        defer { r.release(vaultID: link.vaultID) }
        let base = try XCTUnwrap(r.base(for: link))
        do {
            _ = try await URLSession(configuration: .ephemeral).data(from: base.appendingPathComponent("health"))
            XCTFail("answered")
        } catch {}
        XCTAssertEqual(vault.heads, [])
        XCTAssertEqual(vault.bytes, 0)
    }

    /// A second request on one connection would take the token along.
    func testOneRequestPerConnection() async throws {
        let vault = try StubVault(answers: false)
        let r = route(vault)
        defer { r.release(vaultID: link.vaultID) }
        let base = try XCTUnwrap(r.base(for: link))
        let c = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(base.port!))!, using: .tcp)
        c.start(queue: .global())
        let get = Data("GET /\(base.lastPathComponent)/a HTTP/1.1\r\n\r\n".utf8)
        c.send(content: get, completion: .contentProcessed { _ in })
        try await Task.sleep(nanoseconds: 400_000_000)
        c.send(content: get, completion: .contentProcessed { _ in })
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(vault.heads.count, 1)
        let head = try XCTUnwrap(vault.heads.first)
        XCTAssertFalse(head.contains(base.lastPathComponent))
        XCTAssertEqual(vault.bytes, head.utf8.count)
        c.cancel()
    }

    func testNoFipsNodeNoBase() {
        XCTAssertNil(ArchyVaultRoute { _ in nil }.base(for: link))
    }

    func testSameBaseUntilReleased() throws {
        let vault = try StubVault()
        let r = route(vault)
        let first = try XCTUnwrap(r.base(for: link))
        XCTAssertEqual(r.base(for: link), first)
        r.release(vaultID: link.vaultID)
        XCTAssertNotEqual(r.base(for: link), first)
    }

    // MARK: The signer's port in the same proxy

    /// A replacement port is of the same kind: an Archy one still takes any
    /// request, once, and a signer one only the signer's.
    func testAReplacementPortStaysOfItsKind() async throws {
        let vault = try StubVault()
        let archy = FipsNodeStreamProxy(vault: { .direct(host: "127.0.0.1", port: vault.port, onMesh: { _ in true }) }).replacement()
        XCTAssertNotNil(archy.start())
        defer { archy.stop() }
        let put = try await send("PUT /\(archy.token)/upload HTTP/1.1\r\nContent-Length: 2\r\n\r\nhi", to: archy.port)
        XCTAssertTrue(put.hasSuffix("hi"), put)
        let tooLong = try await send("PUT /\(archy.token)/upload HTTP/1.1\r\nContent-Length: 1\r\n\r\nhi", to: archy.port)
        XCTAssertEqual(tooLong, "", "over its size")
        let bare = try await send("GET /\(archy.token) HTTP/1.1\r\n\r\n", to: archy.port)
        XCTAssertEqual(bare, "", "the signer's request")
        XCTAssertEqual(vault.heads.count, 1)

        let door = try StubDoor(wallet: "", refuse: nil), node = try StubNode(door: door.port)
        let signer = FipsNodeStreamProxy { node.grant() }.replacement()
        XCTAssertNotNil(signer.start())
        defer { signer.stop() }
        let wrong = try await send("PUT /\(signer.token)/upload HTTP/1.1\r\nContent-Length: 2\r\n\r\nhi", to: signer.port)
        XCTAssertEqual(wrong, "")
        XCTAssertEqual(node.tokens, [], "an Archy request never gets to the signer")
        _ = try await send("GET /\(signer.token) HTTP/1.1\r\nHost: x\r\n\r\n", to: signer.port)
        XCTAssertEqual(node.requestLines, ["GET / HTTP/1.1"])
    }

    /// Everything that comes back until the port hangs up, or 2 s.
    private func send(_ text: String, to port: UInt16) async throws -> String {
        let c = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
        return await withCheckedContinuation { back in
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { c.cancel() }
            c.receive(minimumIncompleteLength: 4096, maximumLength: 65536) { d, _, _, _ in
                back.resume(returning: String(decoding: d ?? Data(), as: UTF8.self))
            }
        }
    }

    // MARK: The Mac's tunnel

    func testOnMeshNeedsTheTunnelsOwnAddress() {
        let own = "fd17:a8f6:ef95:c1a9:b9e3:76b:bd43:44ff"
        let tunnel = (name: "utun5", address: own), home = (name: "en0", address: "fd2d:b864:a993::451")
        let vpn = (name: "utun6", address: "fdd0:838e:ab2::2")
        let all = [home, vpn, tunnel]
        XCTAssertTrue(ArchyVaultRoute.isOnMesh(local: own, own: own, interfaces: all))
        XCTAssertTrue(ArchyVaultRoute.isOnMesh(local: own + "%utun5", own: own, interfaces: all))
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: home.address, own: own, interfaces: all), "a home fd… address")
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: vpn.address, own: own, interfaces: all), "another VPN")
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: own, own: own, interfaces: [home, vpn]), "the tunnel is down")
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: own, own: own, interfaces: [(name: "en0", address: own)]))
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: nil, own: own, interfaces: all))
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: "", own: "", interfaces: all))
    }

    func testOwnAddressOnlyFromARunningNode() throws {
        let npub = ArchyVaultTests.npub("44"), own = try XCTUnwrap(FipsNodeRouteLogic.fipsAddress(npub: npub))
        func ask(_ rest: String) -> String? {
            FipsNodeBridge.ownAddress { _ in Data(#"{"v":1,"op":"status","ok":"status",\#(rest)}"#.utf8) }
        }
        XCTAssertEqual(ask(#""running":true,"npub":"\#(npub)","address":"\#(own)","peers":[]"#), own)
        XCTAssertNil(ask(#""running":false"#))
        XCTAssertNil(ask(#""running":false,"npub":"\#(npub)","address":"\#(own)""#))
        XCTAssertNil(ask(#""running":true,"npub":"\#(npub)","address":"fdd0:838e:ab2::2""#), "not its npub's")
        XCTAssertNil(ask(#""running":true,"npub":"\#(npub)""#))
        XCTAssertNil(FipsNodeBridge.ownAddress { _ in throw FipsNodeBridge.Failure.noReply })
    }

    /// Remove ends a request under way, not just the port.
    func testReleaseEndsWhatIsUnderWay() async throws {
        let vault = try StubVault(answers: false)
        let r = route(vault)
        let base = try XCTUnwrap(r.base(for: link))
        let ended = expectation(description: "ended")
        let task = URLSession(configuration: .ephemeral).dataTask(with: base.appendingPathComponent("health")) { _, _, error in
            XCTAssertNotNil(error)
            ended.fulfill()
        }
        task.resume()
        for _ in 0..<100 where vault.heads.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vault.heads.count, 1)
        r.release(vaultID: link.vaultID)
        await fulfillment(of: [ended], timeout: 3)
    }

    /// A box can't point a request at another address.
    func testNoRedirectIsFollowed() async throws {
        let elsewhere = try StubVault()
        let vault = try StubVault(redirect: "http://127.0.0.1:\(elsewhere.port)/x")
        let r = route(vault)
        defer { r.release(vaultID: link.vaultID) }
        let base = try XCTUnwrap(r.base(for: link))
        let (_, response) = try await NoRedirects.session().data(from: base.appendingPathComponent("health"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 307)
        XCTAssertEqual(elsewhere.heads, [])
    }

    func testResolveMustAgreeOnTheAddress() throws {
        let npub = link.nodeNpub, own = try XCTUnwrap(FipsNodeRouteLogic.fipsAddress(npub: link.nodeNpub))
        func reply(_ addr: String) -> Data { Data(#"{"v":1,"op":"resolve","ok":"resolved","npub":"\#(npub)","addr":"\#(addr)","registered":true}"#.utf8) }
        XCTAssertEqual(FipsNodeBridge.resolve(npub: npub) { _ in reply(own) }, own)
        XCTAssertNil(FipsNodeBridge.resolve(npub: npub) { _ in reply("fd2d:b864:a993::451") })
        XCTAssertNil(FipsNodeBridge.resolve(npub: npub) { _ in throw FipsNodeBridge.Failure.noReply })
        var asked = ""
        _ = FipsNodeBridge.resolve(npub: npub) { asked = String(decoding: $0, as: UTF8.self); return reply(own) }
        XCTAssertFalse(asked.contains(".fips"))
    }
}

/// Reads one request per connection and answers with its own body.
private final class StubVault: @unchecked Sendable {
    let port: UInt16
    private let redirect: String?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "StubVault")
    private var _heads: [String] = [], _bytes = 0
    var heads: [String] { queue.sync { _heads } }
    var bytes: Int { queue.sync { _bytes } }

    init(answers: Bool = true, redirect: String? = nil) throws {
        self.redirect = redirect
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        var accept: ((NWConnection) -> Void)?
        listener.newConnectionHandler = { accept?($0) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        port = listener.port?.rawValue ?? 0
        queue.sync { accept = { [unowned self] c in c.start(queue: self.queue); self.read(c, Data(), answers) } }
    }

    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ have: Data, _ answers: Bool) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self, err == nil else { return }
            self._bytes += d?.count ?? 0
            let all = have + (d ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: all[..<end.upperBound], as: UTF8.self)
                if self._heads.isEmpty || have.range(of: Data("\r\n\r\n".utf8)) == nil { self._heads.append(head) }
                let length = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = all[end.upperBound...]
                if answers, body.count >= length {
                    let start = self.redirect.map { "307 Temporary Redirect\r\nLocation: \($0)" } ?? "200 OK"
                    let reply = Data("HTTP/1.1 \(start)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n".utf8) + body
                    c.send(content: reply, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                    return
                }
            }
            if !done { self.read(c, all, answers) }
        }
    }
}
