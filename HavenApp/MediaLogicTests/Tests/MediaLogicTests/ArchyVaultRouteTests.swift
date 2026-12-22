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

    // MARK: The Mac's tunnel

    func testOnMeshNeedsTheTunnelsOwnAddress() {
        let tunnel = (name: "utun5", address: "fd17:a8f6:ef95:c1a9:b9e3:76b:bd43:44ff")
        let home = (name: "en0", address: "fd2d:b864:a993::451")
        XCTAssertTrue(ArchyVaultRoute.isOnMesh(local: tunnel.address, interfaces: [home, tunnel]))
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: home.address, interfaces: [home, tunnel]), "a home fd… address")
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: tunnel.address, interfaces: [home]))
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: "fd7a:115c:a1e0::1", interfaces: [("utun3", "fd7a:115c:a1e0::1")]), "Tailscale")
        XCTAssertFalse(ArchyVaultRoute.isOnMesh(local: nil, interfaces: [tunnel]))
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
    private let listener: NWListener
    private let queue = DispatchQueue(label: "StubVault")
    private var _heads: [String] = [], _bytes = 0
    var heads: [String] { queue.sync { _heads } }
    var bytes: Int { queue.sync { _bytes } }

    init(answers: Bool = true) throws {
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
                    let reply = Data("HTTP/1.1 200 OK\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n".utf8) + body
                    c.send(content: reply, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                    return
                }
            }
            if !done { self.read(c, all, answers) }
        }
    }
}
