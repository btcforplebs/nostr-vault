import Network
import XCTest
@testable import MediaLogic

/// A media server that says "stored" must also serve the photo, or it has
/// failed: nostr.media kept nothing and posts went out with dead links
/// (2026-12-25). These run the app's own `uploadToServer` against a server on
/// this Mac.
final class HostedFileCheckTests: XCTestCase {
    private let sha = String(repeating: "ab", count: 32)
    private let photo = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func check(timeout: TimeInterval = 5) -> HostedFileCheck {
        HostedFileCheck(pauses: [0.05, 0.05, 0.05, 0.05], timeout: timeout, applies: { _ in true })
    }

    private func upload(to server: StubMediaServer, check: HostedFileCheck? = nil) async -> URL? {
        let blossom = BlossomService(configService: ConfigService.shared, nostrService: NostrService())
        return await blossom.uploadToServer(source: .data(photo), url: server.base, sha256: sha, contentType: "image/jpeg",
                                            useLocalhostSession: false, authBase64: "dGVzdA==", check: check ?? self.check())
    }

    func testAPhotoThatLoadsIsDoneAfterOneAsk() async throws {
        let server = try await StubMediaServer { _, _ in .status(206) }
        defer { server.stop() }
        let link = await upload(to: server)
        XCTAssertEqual(link?.absoluteString, "\(server.base)/\(sha).jpg")
        let asks = server.asks
        XCTAssertEqual(asks.map(\.method), ["GET"])
        XCTAssertTrue(asks[0].target.hasPrefix("/\(sha).jpg?nv="), asks[0].target)
        XCTAssertFalse(asks[0].head.lowercased().contains("authorization"), "the check is never signed")
    }

    func testAServerThatKeepsNothingHasFailed() async throws {
        for code in [404, 410] {
            let server = try await StubMediaServer { _, _ in .status(code) }
            defer { server.stop() }
            BlossomRefusals.shared.clear(sha256: sha)
            let link = await upload(to: server)
            XCTAssertNil(link, "\(code)")
            XCTAssertEqual(server.uploads, 1, "not sent up again in the same try")
            XCTAssertTrue(BlossomRefusals.shared.take(sha256: sha).isEmpty, "a waiting post keeps trying")
        }
    }

    func testTheNextServerGetsThePost() async throws {
        let loses = try await StubMediaServer { _, _ in .status(404) }
        let keeps = try await StubMediaServer { _, _ in .status(200) }
        defer { loses.stop(); keeps.stop() }
        let link = await FirstAnswer.first([{ await self.upload(to: loses) }, { await self.upload(to: keeps) }])
        XCTAssertEqual(link?.absoluteString, "\(keeps.base)/\(sha).jpg")
    }

    /// No link means `uploadAndMirror` answers `.savedOnDevice` and the post
    /// goes to the queue instead of out.
    func testWhenEveryServerLosesItThereIsNoLinkToPost() async throws {
        let one = try await StubMediaServer { _, _ in .status(404) }
        let two = try await StubMediaServer { _, _ in .status(410) }
        defer { one.stop(); two.stop() }
        let link = await FirstAnswer.first([{ await self.upload(to: one) }, { await self.upload(to: two) }])
        XCTAssertNil(link)
    }

    func testAPhotoThatTurnsUpLateIsDone() async throws {
        let server = try await StubMediaServer { ask, _ in .status(ask < 3 ? 404 : 200) }
        defer { server.stop() }
        let link = await upload(to: server)
        XCTAssertNotNil(link)
        XCTAssertEqual(server.asks.count, 3)
    }

    /// A server's cache can keep a 404 for hours, for this check and for
    /// readers: every ask has its own address, and the plain link comes last.
    func testNoAskLeavesACachedNotFoundBehind() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        _ = await upload(to: server)
        let targets = server.asks.map(\.target)
        XCTAssertEqual(targets.count, 6)
        XCTAssertEqual(Set(targets).count, 6)
        XCTAssertEqual(targets.firstIndex { !$0.contains("?") }, 5)
    }

    func testAServerThatRefusesQueriesIsAskedPlainlyOnceMore() async throws {
        let server = try await StubMediaServer { _, target in .status(target.contains("?") ? 404 : 200) }
        defer { server.stop() }
        let link = await upload(to: server)
        XCTAssertNotNil(link)
    }

    func testAServerThatDoesNotAnswerTheCheckStillCounts() async throws {
        let server = try await StubMediaServer { _, _ in .silence }
        defer { server.stop() }
        let link = await upload(to: server, check: check(timeout: 0.5))
        XCTAssertNotNil(link)
        XCTAssertEqual(server.asks.count, 1)
    }

    func testARefusalOrServerErrorStillCounts() async throws {
        for code in [401, 403, 429, 500, 503] {
            let server = try await StubMediaServer { _, _ in .status(code) }
            defer { server.stop() }
            let link = await upload(to: server)
            XCTAssertNotNil(link, "\(code)")
        }
    }

    /// The owner's Vault answers 404 over the mesh until the note is out.
    func testHomeAndMeshLinksAreNotAsked() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        let link = await upload(to: server, check: HostedFileCheck())
        XCTAssertNotNil(link)
        XCTAssertTrue(server.asks.isEmpty)
        let applies = HostedFileCheck().applies
        XCTAssertFalse(applies(URL(string: "http://npub1abc.fips/\(sha)")!))
        XCTAssertFalse(applies(URL(string: "http://192.168.1.20:3355/\(sha)")!))
        XCTAssertTrue(applies(URL(string: "https://nostr.media/\(sha).jpg")!))
    }

    func testTheRepeatsTakeAboutFiveSeconds() {
        XCTAssertEqual(HostedFileCheck().pauses.reduce(0, +), 5, accuracy: 0.5)
    }

    func testALinkWithAQueryKeepsIt() {
        let link = HostedFileCheck.pastCache(URL(string: "https://cdn.example/a.jpg?x=1%2B2")!)
        XCTAssertTrue(link.absoluteString.hasPrefix("https://cdn.example/a.jpg?x=1%2B2&nv="), link.absoluteString)
    }
}

/// A media server on `[::1]`: takes every `PUT /upload` with a full blob
/// descriptor, and answers each GET as the test says.
private final class StubMediaServer: @unchecked Sendable {
    enum Reply { case status(Int), silence }
    struct Ask { let method: String, target: String, head: String }

    private(set) var base = ""
    private let listener: NWListener
    private let lock = NSLock()
    private var gets: [Ask] = []
    private var puts = 0
    private var open: [NWConnection] = []
    /// The number of this ask, from 1, and its path with query.
    private let onGet: @Sendable (Int, String) -> Reply

    var asks: [Ask] { lock.withLock { gets } }
    var uploads: Int { lock.withLock { puts } }

    init(onGet: @escaping @Sendable (Int, String) -> Reply) async throws {
        self.onGet = onGet
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "::1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.lock.withLock { self?.open.append(connection) }
            connection.start(queue: .global())
            self?.read(connection, Data())
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready, .failed: listener.stateUpdateHandler = nil; ready.resume()
                default: break
                }
            }
            listener.start(queue: .global())
        }
        base = "http://[::1]:\(try XCTUnwrap(listener.port).rawValue)"
    }

    func stop() {
        listener.cancel()
        lock.withLock { open }.forEach { $0.cancel() }
    }

    private func read(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            let all = soFar + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if !done, error == nil { self.read(connection, all) }
                return
            }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            let length = head.lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            guard all.count - end.upperBound >= length else {
                if !done, error == nil { self.read(connection, all) }
                return
            }
            self.answer(connection, head)
        }
    }

    private func answer(_ connection: NWConnection, _ head: String) {
        let line = head.prefix { $0 != "\r" && $0 != "\r\n" }.split(separator: " ").map(String.init)
        guard line.count >= 2 else { return connection.cancel() }
        if line[0] == "PUT" {
            lock.withLock { puts += 1 }
            let sha = String(repeating: "ab", count: 32)
            return send(connection, 200, #"{"url":"\#(base)/\#(sha).jpg","sha256":"\#(sha)","size":4,"type":"image/jpeg","uploaded":1}"#)
        }
        let number = lock.withLock { () -> Int in
            gets.append(Ask(method: line[0], target: line[1], head: head))
            return gets.count
        }
        if case .status(let code) = onGet(number, line[1]) { send(connection, code, "x") }
    }

    private func send(_ connection: NWConnection, _ code: Int, _ body: String) {
        let reply = "HTTP/1.1 \(code) Test\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
