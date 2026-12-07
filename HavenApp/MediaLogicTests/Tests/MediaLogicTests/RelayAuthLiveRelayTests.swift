import Combine
import XCTest
@testable import MediaLogic

/// Real sockets against a local relay that requires NIP-42 before any read
/// or post, like nostr.land / aggr.nostr.land
/// (RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md): AUTH on connect,
/// `CLOSED "auth-required:"` for every REQ and `OK false "auth-required:"`
/// for every EVENT until the socket signs in.
///
/// Run the relay (khatru from haven-go/third_party; its ~40-line main.go is
/// in the research doc's appendix and the PR description) and point the
/// tests at it, with `nak` installed for throwaway keys and signatures:
///     NV_AUTH_RELAY=ws://127.0.0.1:7943 swift test --filter RelayAuthLiveRelayTests
/// Skipped without `NV_AUTH_RELAY`.
final class RelayAuthLiveRelayTests: XCTestCase {
    private var relay = ""
    private var nak = ""
    private var secret = ""
    private var pubkey = ""
    private var bag = Set<AnyCancellable>()

    override func setUpWithError() throws {
        guard let url = ProcessInfo.processInfo.environment["NV_AUTH_RELAY"], !url.isEmpty else {
            throw XCTSkip("NV_AUTH_RELAY not set (local auth-required relay)")
        }
        relay = url
        nak = ["\(NSHomeDirectory())/go/bin/nak", "/opt/homebrew/bin/nak", "/usr/local/bin/nak"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? ""
        try XCTSkipIf(nak.isEmpty, "nak not found")
        // A fresh throwaway key per test: never a real account.
        secret = try run(["key", "generate"]).trimmingCharacters(in: .whitespacesAndNewlines)
        pubkey = try run(["key", "public", secret]).trimmingCharacters(in: .whitespacesAndNewlines)
        RelayAuthResponder.shared.reset()
    }

    override func tearDown() {
        bag.removeAll()
        RelayAuthResponder.shared.reset()
    }

    // MARK: - Reads (threads, profiles, hashtags, search…)

    /// A read socket that opted in signs in, the relay's CLOSED is not the
    /// end (`closedAwaitsSignIn`), and the resent REQ is answered.
    func testOwnRelayReadSignsInAndIsAnswered() throws {
        install(signDelay: 0)
        let id = try seed()
        let result = read(optIn: true, id: id)
        XCTAssertEqual(result.events, [id], "the note on the paid relay comes back")
        XCTAssertTrue(result.eose, "the resent REQ is answered with EOSE")
        XCTAssertEqual(result.endedOnClosed, false, "the auth-required CLOSED did not end the read")
    }

    /// Main is busy while the relay answers: the CLOSED, the AUTH's OK and the
    /// resend are all handled on the socket queue before the reader (on main)
    /// sees the CLOSED. It must still not end the read (Tron #3210 item 1).
    func testReadWithBusyMainStillGetsTheResentAnswer() throws {
        install(signDelay: 0)
        let id = try seed()
        let result = read(optIn: true, id: id, busyMain: 1.5)
        XCTAssertEqual(result.events, [id])
        XCTAssertTrue(result.eose)
        XCTAssertEqual(result.endedOnClosed, false)
    }

    /// Control: the same read without the opt-in (every secondary read on
    /// master) ends on the relay's CLOSED with nothing.
    func testReadWithoutOptInEndsOnClosedEmpty() throws {
        install(signDelay: 0)
        let id = try seed()
        let result = read(optIn: false, id: id)
        XCTAssertEqual(result.events, [])
        XCTAssertEqual(result.endedOnClosed, true)
    }

    /// A relay that isn't in the account's own lists is never signed in to:
    /// the opted-in read still ends on CLOSED, unsigned.
    func testNotOwnRelayIsNotSignedIn() throws {
        install(signDelay: 0, own: false)
        let id = try seed()
        var signed = false
        RelayAuthResponder.shared.install(signer: { _, _, _ in signed = true; return nil })
        let result = read(optIn: true, id: id)
        XCTAssertEqual(result.events, [])
        XCTAssertEqual(result.endedOnClosed, true)
        XCTAssertFalse(signed, "no AUTH to a relay outside the account's lists")
    }

    // MARK: - Posts: a slow signer must not lose the post

    /// The signer takes longer than the post's wait (a bunker over ~10 s,
    /// scaled down: 1 s wait, 3 s signature). The wait holds while the
    /// sign-in is pending and the resent EVENT gets its OK.
    func testSlowSignInHoldsThePublishTimeout() throws {
        install(signDelay: 3)
        let outcome = publish(wait: 1, step: 0.25, cap: 20)
        XCTAssertEqual(outcome, "accepted", "the post landed after the slow sign-in")
        XCTAssertEqual(try query().count, 1, "the relay has the post")
    }

    /// Main is busy until the resent post's OK is in too: the first OK false
    /// is not reported as a failure (Tron #3210 item 3).
    func testPostWithBusyMainIsNotReportedFailed() throws {
        install(signDelay: 0)
        let outcome = publish(wait: 5, step: 0.25, cap: 20, busyMain: 1.5)
        XCTAssertEqual(outcome, "accepted")
        XCTAssertEqual(try query().count, 1)
    }

    /// The hold is bounded: a signer that never answers still times out at the cap.
    func testHoldEndsAtTheCap() throws {
        install(signDelay: 30)
        let start = Date()
        let outcome = publish(wait: 0.5, step: 0.25, cap: 2, deadline: 10)
        XCTAssertEqual(outcome, "timeout")
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    // MARK: - Helpers

    private func install(signDelay: TimeInterval, own: Bool = true) {
        RelayAuthResponder.shared.update(.init(account: pubkey, ownKeys: own ? [RelayStatusBook.key(relay)] : [],
                                               signsSilently: true, canSign: true))
        let nak = self.nak, secret = self.secret
        RelayAuthResponder.shared.install(signer: { url, challenge, _ in
            if signDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(signDelay * 1_000_000_000)) }
            guard let json = try? Self.run(nak, ["event", "-k", "22242", "--sec", secret, "-c", "",
                                                 "-t", "relay=\(url)", "-t", "challenge=\(challenge)"]),
                  let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let id = obj["id"] as? String,
                  let frame = try? JSONSerialization.data(withJSONObject: ["AUTH", obj]) else { return nil }
            return (id, String(decoding: frame, as: UTF8.self))
        })
    }

    /// Posts a note through nak (which signs in itself); returns its id.
    private func seed() throws -> String {
        let out = try run(["event", "--sec", secret, "--auth", "-c", "nip42 test \(UUID().uuidString)", relay])
        let line = out.split(separator: "\n").first { $0.hasPrefix("{") } ?? ""
        let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        return try XCTUnwrap(obj?["id"] as? String)
    }

    private func query() throws -> [String] {
        try run(["req", "--sec", secret, "--auth", "-a", pubkey, relay])
            .split(separator: "\n").filter { $0.hasPrefix("{") }.map(String.init)
    }

    private struct ReadResult { var events: [String] = []; var eose = false; var endedOnClosed: Bool? }

    /// The shape of the app's secondary reads: one REQ, done on EOSE or CLOSED.
    /// `busyMain`: the reader runs on main, and main sleeps that long right
    /// after the REQ goes out, so the socket queue reads every answer first.
    private func read(optIn: Bool, id: String, busyMain: TimeInterval = 0) -> ReadResult {
        let client = WebSocketClient()
        if optIn { client.answerRelayAuth() }
        let subId = "t-\(UUID().uuidString.prefix(6))"
        var result = ReadResult()
        var done = false
        let frames: AnyPublisher<String, Never> = busyMain > 0
            ? client.messageSubject.receive(on: DispatchQueue.main).eraseToAnyPublisher()
            : client.messageSubject.eraseToAnyPublisher()
        frames.sink { text in
            guard !done, let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
                  let type = json.first as? String, json.count >= 2, json[1] as? String == subId else { return }
            if type == "EVENT", let ev = json[safe: 2] as? [String: Any], let eid = ev["id"] as? String {
                result.events.append(eid)
            } else if type == "EOSE" || type == "CLOSED" {
                if client.closedAwaitsSignIn(type, subId) { return }
                result.eose = type == "EOSE"
                result.endedOnClosed = type == "CLOSED"
                done = true
            }
        }.store(in: &bag)
        client.$connectionState.first { $0 == .connected }.sink { _ in
            let req = "[\"REQ\",\"\(subId)\",{\"ids\":[\"\(id)\"]}]"
            client.send(text: req)
            if busyMain > 0 { DispatchQueue.main.async { Thread.sleep(forTimeInterval: busyMain) } }
        }.store(in: &bag)
        client.connect(url: URL(string: relay)!)
        spin(until: 8) { done }
        client.disconnect()
        return result
    }

    /// The shape of `broadcastRawEvent`: OK true/false, or the publish timeout.
    private func publish(wait: TimeInterval, step: TimeInterval, cap: TimeInterval, deadline: TimeInterval = 20,
                         busyMain: TimeInterval = 0) -> String? {
        guard let json = try? run(["event", "--sec", secret, "-c", "post \(UUID().uuidString)"]),
              let line = json.split(separator: "\n").first(where: { $0.hasPrefix("{") }),
              let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let eventId = event["id"] as? String,
              let frame = try? JSONSerialization.data(withJSONObject: ["EVENT", event]) else { return nil }
        let client = WebSocketClient()
        client.answerRelayAuth()
        var outcome: String?
        client.messageSubject.receive(on: DispatchQueue.main).sink { text in
            guard outcome == nil, let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
                  json.count >= 3, json[0] as? String == "OK", json[1] as? String == eventId else { return }
            let ok = json[2] as? Bool ?? false
            if !ok, client.takeAuthRefusal(eventId) { return }
            outcome = ok ? "accepted" : "refused: \(json[safe: 3] ?? "")"
        }.store(in: &bag)
        client.$connectionState.first { $0 == .connected }.receive(on: DispatchQueue.main).sink { _ in
            client.send(text: String(decoding: frame, as: UTF8.self))
            client.schedulePublishTimeout(eventId: eventId, wait: wait, step: step, cap: cap,
                                          isDone: { outcome != nil }) { outcome = "timeout" }
            if busyMain > 0 { DispatchQueue.main.async { Thread.sleep(forTimeInterval: busyMain) } }
        }.store(in: &bag)
        client.connect(url: URL(string: relay)!)
        spin(until: deadline) { outcome != nil }
        client.disconnect()
        return outcome
    }

    private func spin(until seconds: TimeInterval, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func run(_ args: [String]) throws -> String { try Self.run(nak, args) }

    private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
