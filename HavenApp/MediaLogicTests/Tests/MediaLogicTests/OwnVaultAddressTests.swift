import XCTest
@testable import MediaLogic

/// A post for chosen relays goes to the owner's own vaults marked, so they
/// store it without blasting it; every other relay gets its plain address.
final class OwnVaultAddressTests: XCTestCase {
    private let npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"

    private var config: HavenConfig {
        var c = HavenConfig()
        c.relayURL = ""
        c.relayPort = 3355
        c.desktopVaults = [
            DesktopVault(id: "https:mac.example", name: "Mac", httpsURL: "https://mac.example", order: 0),
            DesktopVault(id: "https:box.example:8443", name: "Box", httpsURL: "https://box.example:8443", order: 1),
            DesktopVault(id: "mesh", name: "Mesh", meshNpub: npub, order: 2)]
        // A mesh vault counts while its Mac is in My Devices.
        c.meshDevices = [MeshDevice(npub: npub, name: "Mesh", role: .mac)]
        return c
    }

    private func sending(_ relay: String, _ c: HavenConfig? = nil) -> String {
        OwnVaultAddress.sending(to: relay, config: c ?? config, ownNpub: nil)
    }

    override func tearDown() {
        RelayBlocklist.set([])
        super.tearDown()
    }

    func testThisDevicesVaultIsMarked() {
        for relay in ["ws://127.0.0.1:3355", "wss://127.0.0.1:3355", "wss://localhost:3355", "ws://[::1]:3355"] {
            XCTAssertEqual(sending(relay), relay + "?pulled=1")
        }
    }

    func testAnotherRelayAppOnThisDeviceStaysPlain() {
        for relay in ["ws://127.0.0.1:4869", "ws://localhost:7777", "ws://localhost", "wss://127.0.0.1"] {
            XCTAssertEqual(sending(relay), relay)
        }
    }

    func testThisVaultsOwnWebAddressIsMarkedListedOrNot() {
        var c = config
        c.relayURL = "https://home.example/"
        for listed in [nil, true, false] as [Bool?] {
            c.publicOnWeb = listed
            XCTAssertEqual(sending("wss://home.example", c), "wss://home.example?pulled=1")
            XCTAssertEqual(sending("ws://127.0.0.1:3355", c), "ws://127.0.0.1:3355?pulled=1")
        }
        XCTAssertEqual(sending("wss://home.example"), "wss://home.example")
    }

    func testDesktopVaultsAreMarkedByWebAddress() {
        for relay in ["wss://mac.example", "wss://MAC.example:443", "wss://mac.example.", "wss://mac.example/inbox",
                      "wss://box.example:8443"] {
            XCTAssertEqual(sending(relay), relay + "?pulled=1")
        }
    }

    func testDesktopVaultsAreMarkedByMeshAddress() {
        XCTAssertEqual(sending("ws://\(npub).fips"), "ws://\(npub).fips?pulled=1")
        var c = config
        c.desktopVaults = []
        c.meshDevices = []
        XCTAssertEqual(sending("ws://\(npub).fips", c), "ws://\(npub).fips", "someone else's")
    }

    func testTheOldMacSlotCounts() {
        var c = config
        c.desktopVaults = []
        c.macRelayURL = "slot.example"
        XCTAssertEqual(sending("wss://slot.example", c), "wss://slot.example?pulled=1")
    }

    func testOtherRelaysStayPlain() {
        for relay in ["wss://relay.example", "wss://mac.example.org", "wss://sub.mac.example", "wss://mac.example:7000",
                      "wss://box.example", "wss://relay.example/?a=b", "ws://mac.local:3355", "ws://192.168.1.9:3355", ""] {
            XCTAssertEqual(sending(relay), relay)
        }
    }

    func testAVaultUnderAPathLeavesItsNeighboursPlain() {
        var c = config
        c.relayURL = "shared.example/vault"
        XCTAssertEqual(sending("wss://shared.example/vault", c), "wss://shared.example/vault?pulled=1")
        XCTAssertEqual(sending("wss://shared.example/vault2", c), "wss://shared.example/vault2")
        XCTAssertEqual(sending("wss://shared.example", c), "wss://shared.example")
    }

    /// The mark must not get a post past the blocklist, which knows an
    /// address with a path only by its exact spelling.
    func testABlockedAddressStaysBlocked() {
        RelayBlocklist.set(["wss://mac.example/inbox"])
        XCTAssertTrue(RelayBlocklist.isBlocked(sending("wss://mac.example/inbox")))
    }

    // MARK: - Wiring

    /// Both ways out end in `send`, the only place the mark is added, and
    /// answers are kept under the picked address.
    func testBothWaysOutAreMarkedOnlyWhenSending() throws {
        let send = try AppSource.part(of: "Services/StrictRelayPost.swift", from: "static func send(", to: "/// Whether any of")
        XCTAssertTrue(send.contains("let address = OwnVaultAddress.sending(to: relay, config: config)"))
        XCTAssertTrue(send.contains("broadcastRawEvent(raw, to: [address]) { _, success, message in"))
        XCTAssertTrue(send.contains("refusals.append((relay, message))"))
        XCTAssertTrue(send.contains("tally.record(relay: relay,"))
        let accepted = try AppSource.part(of: "Services/StrictRelayPost.swift", from: "static func accepted(", to: "static func rawDict(")
        XCTAssertTrue(accepted.contains("send(event, to: relays, nostrService: nostrService)"))

        XCTAssertTrue(try AppSource.read("Services/PendingPostManager.swift").contains("StrictRelayPost.send(event, to: relays"))
        XCTAssertTrue(try AppSource.read("Services/MediaPostQueue.swift").contains("StrictRelayPost.accepted(event, by: relays"))
        for path in ["Services/PendingPostManager.swift", "Services/MediaPostQueue.swift",
                     "Services/Nostr/NostrService+Broadcast.swift", "Views/Compose/ComposeView+Posting.swift"] {
            XCTAssertFalse(try AppSource.read(path).contains("OwnVaultAddress"), path)
        }
    }
}
