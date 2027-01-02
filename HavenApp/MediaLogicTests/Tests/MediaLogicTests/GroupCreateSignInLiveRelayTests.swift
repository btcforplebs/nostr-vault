import Combine
import XCTest
@testable import MediaLogic

/// Real sockets against a local pyramid, which refuses a 9007 with
/// "auth-required: must authenticate before creating a group" until the
/// socket signs in (and sends AUTH only then). The create's path as
/// `GroupService` runs it: `GroupSend`, `GroupCreateSignIn.shouldAsk`,
/// `signInForRefused`, then the wait's `verdict`. The signer stands in for a
/// signer app (`nak`). Run pyramid on 127.0.0.1 with groups on and a member key:
///     NV_GROUP_PYRAMID=ws://127.0.0.1:3399 NV_GROUP_PYRAMID_SEC=<member nsec/hex> \
///       swift test --filter GroupCreateSignInLiveRelayTests
/// Skipped without them.
final class GroupCreateSignInLiveRelayTests: XCTestCase {
    private var relay = "", secret = "", pubkey = "", nak = ""
    private var bag = Set<AnyCancellable>()

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let r = env["NV_GROUP_PYRAMID"], let s = env["NV_GROUP_PYRAMID_SEC"], !r.isEmpty, !s.isEmpty else {
            throw XCTSkip("NV_GROUP_PYRAMID not set (local pyramid)")
        }
        relay = r; secret = s
        nak = ["\(NSHomeDirectory())/go/bin/nak", "/opt/homebrew/bin/nak", "/usr/local/bin/nak"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? ""
        try XCTSkipIf(nak.isEmpty, "nak not found")
        pubkey = try run(["key", "public", secret]).trimmingCharacters(in: .whitespacesAndNewlines)
        RelayAuthResponder.shared.reset()
    }

    override func tearDown() { bag.removeAll(); RelayAuthResponder.shared.reset() }

    func testSignerAccountCreatesAfterApproving() throws {
        install(signerSigns: true)
        let (state, asks) = try create()
        XCTAssertEqual(state, .sent, "the relay took the create sent once more")
        XCTAssertEqual(asks, 1)
    }

    func testSignerDeclinesSaysSignInFirst() throws {
        install(signerSigns: false)
        let (state, asks) = try create()
        XCTAssertEqual(state, .failed(GroupCreateSignIn.needed))
        XCTAssertEqual(asks, 1)
    }

    func testKeyInVaultCreatesAsToday() throws {
        install(signerSigns: true, silent: true)
        let (state, asks) = try create()
        XCTAssertEqual(state, .sent)
        XCTAssertEqual(asks, 0, "no signer-app ask: it signed in by itself")
    }

    // MARK: - Helpers

    private func install(signerSigns: Bool, silent: Bool = false) {
        RelayAuthResponder.shared.update(.init(account: pubkey, ownKeys: [RelayStatusBook.key(relay)],
                                               signsSilently: silent, canSign: true))
        let nak = self.nak, secret = self.secret
        RelayAuthResponder.shared.install(signer: { url, challenge, _ in
            guard signerSigns,
                  let json = try? Self.run(nak, ["event", "-k", "22242", "--sec", secret, "-c", "",
                                                 "-t", "relay=\(url)", "-t", "challenge=\(challenge)"]),
                  let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let id = obj["id"] as? String,
                  let frame = try? JSONSerialization.data(withJSONObject: ["AUTH", obj]) else { return nil }
            return (id, String(decoding: frame, as: UTF8.self))
        })
    }

    /// One Create tap: the outcome, and how many times the signer app was asked.
    private func create() throws -> (GroupSend.State, Int) {
        let out = try run(["event", "--sec", secret, "-k", "9007", "-t", "h=nvtest\(Int.random(in: 100_000...999_999))", "-c", ""])
        let line = try XCTUnwrap(out.split(separator: "\n").first { $0.hasPrefix("{") })
        let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let id = try XCTUnwrap(event["id"] as? String)
        let frame = String(decoding: try JSONSerialization.data(withJSONObject: ["EVENT", event]), as: UTF8.self)

        let client = WebSocketClient()
        client.answerRelayAuth()
        var send = GroupSend(eventId: id, duplicateIsSent: false)
        var ask = GroupCreateSignIn()
        var asks = 0
        var state: GroupSend.State?
        var askedAt: Date?
        client.messageSubject.receive(on: DispatchQueue.main).sink { text in
            guard state == nil, let f = RelayFrame.parse(text), let answer = GroupFrames.answer(f.json) else { return }
            let resend = client.awaitsAuthRetry(id)
            if !RelayAuthResponder.shared.currentPolicy.signsSilently, ask.shouldAsk(answer, willResend: resend) {
                guard client.signInForRefused(id) else { state = send.fail(GroupCreateSignIn.needed); return }
                asks += 1
                askedAt = Date()
                return
            }
            if let next = send.record(answer, willResend: resend) { state = next }
        }.store(in: &bag)
        client.$connectionState.first { $0 == .connected }.receive(on: DispatchQueue.main).sink { _ in
            client.send(text: frame)
        }.store(in: &bag)
        client.connect(url: URL(string: relay)!)

        var last: RelayAuthState.SignInProgress?
        var since = Date()
        let end = Date().addingTimeInterval(20)
        while state == nil && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(GroupCreateSignIn.step))
            guard state == nil, let askedAt else { continue }
            let progress = client.signInProgress
            if progress != last { last = progress; since = Date() }
            if let why = GroupCreateSignIn.verdict(progress, elapsed: Date().timeIntervalSince(askedAt),
                                                   settled: Date().timeIntervalSince(since)) {
                state = send.fail(why)
            }
        }
        client.disconnect()
        return (state ?? .failed("no answer"), asks)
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
