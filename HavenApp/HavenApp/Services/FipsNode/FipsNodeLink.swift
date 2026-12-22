#if os(macOS)
import AppKit
#endif
import Foundation
import os.log

private let logger = Logger(subsystem: "com.havenapp", category: "fips-node-link")

/// On master only the iPhone and iPad side is used (`presence`). `start`, the
/// Mac's side, comes with #4009's own port; until then nothing calls it.
///
/// Nostr Vault's one checked link to FIPS Node on this device. On the Mac: a signed v2
/// `hello` on launch, on coming to the front, and every 30 s while the app
/// runs, under the name "Nostr Vault" (FIPS Node's Apps list shows it
/// "Active now"). The node npub is pinned on first sight, its address is
/// worked out from the npub here, and the link is up only while a utun
/// holds that address. "Connected to FIPS Node", site hosting and the mesh
/// browser's other ports read it; nothing reads an unsigned `status`.
/// iPhone and iPad: the same hello, asked only when the mesh browser opens a
/// page (`presence`); the rest of the app keeps its own paths there.
@MainActor
final class FipsNodeLink: ObservableObject {
    static let shared = FipsNodeLink()

    @Published private(set) var state: FipsNodeLinkLogic.State = .unknown

    #if os(macOS)
    private var timer: Timer?
    #endif
    private var asking: Task<FipsNodeLinkLogic.State, Never>?

    /// The node and its address while connected, else nil.
    var node: (npub: String, address: String)? {
        if case let .connected(npub, address) = state { return (npub, address) }
        return nil
    }

    var label: String { FipsNodeLinkLogic.label(state) }

    static var pinned: String? {
        get { UserDefaults.standard.string(forKey: FipsNodeLinkLogic.pinKey) }
        set { UserDefaults.standard.set(newValue, forKey: FipsNodeLinkLogic.pinKey) }
    }

    #if os(macOS)
    /// Idempotent: say hello now, then every 30 s and on each return to the front.
    func start() {
        guard timer == nil else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: FipsNodeLinkLogic.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }
    #else
    /// Where FIPS Node stands now, for the mesh browser.
    func presence() async -> FipsNodePresence {
        guard FipsNodeBridgeClient.fipsNodeInstalled else { return .notInstalled }
        var link = await refresh()
        var asked = 1
        while asked < FipsNodePresence.tries, FipsNodePresence.worthAskingAgain(link) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            link = await refresh()
            asked += 1
        }
        return .of(installed: true, link: link)
    }
    #endif

    /// One hello; a second ask while one is in flight gets its answer.
    @discardableResult
    func refresh() async -> FipsNodeLinkLogic.State {
        if let asking { return await asking.value }
        let ask = Task { await askNow() }
        asking = ask
        let next = await ask.value
        asking = nil
        return next
    }

    private func askNow() async -> FipsNodeLinkLogic.State {
        let pinned = Self.pinned
        let hello = await Task.detached { Self.hello(pinned: pinned) }.value
        if case let .node(npub) = hello, pinned == nil {
            Self.pinned = npub
            logger.notice("[link] pinned FIPS Node \(npub.prefix(16), privacy: .public)")
        }
        if case .notYours = hello { logger.error("[link] the bridge proved a key that isn't the pinned node") }
        let next = FipsNodeLinkLogic.state(hello, interfaces: FipsURL.interfaceAddresses())
        if next != state { state = next }
        return next
    }

    /// Trust the node that answers now (after a FIPS Node key reset or
    /// reinstall). The view asks first.
    func forgetPinnedNode() async {
        logger.notice("[link] pinned FIPS Node forgotten")
        // A hello in flight still checks against the old key.
        _ = await asking?.value
        Self.pinned = nil
        await refresh()
    }

    // MARK: - One hello

    nonisolated static func hello(pinned: String?) -> FipsNodeLinkLogic.Hello? {
        let nc = random(16), app = random(32)
        guard let request = FipsNodeLinkLogic.request(app: app, nc: nc),
              let reply = try? FipsNodeBridgeClient.ask(request) else { return nil }
        return FipsNodeLinkLogic.check(reply, nc: nc, app: app, pinned: pinned, verify: verify)
    }

    /// BIP-340 through the engine (haven-go fips_node_hello.go).
    nonisolated static func verify(_ x: Data, _ digest: Data, _ sig: Data) -> Bool {
        let h = FipsNodeLinkLogic.hex
        return h(x).withCString { k in
            h(digest).withCString { d in
                h(sig).withCString { s in
                    VerifyFipsNodeHelloC(UnsafeMutablePointer(mutating: k), UnsafeMutablePointer(mutating: d),
                                         UnsafeMutablePointer(mutating: s)) == 1
                }
            }
        }
    }

    nonisolated private static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }
}
