import XCTest
@testable import MediaLogic

/// A show key's public 10002 never names a home Vault (Tron must-fix,
/// 3.3.3 release check): only wss:// relays others can reach, and never a
/// Desktop Vault, even one with a public name.
final class ShowRelayListPublicTests: XCTestCase {
    func testPrivateAndPlainRelaysNeverReachTheTags() {
        let list = PodcastEventBuilder.relayList(writeRelays: [
            "wss://192.168.1.20:4869",
            "wss://mac.tail1234.ts.net",
            "wss://studio.local",
            "ws://relay.example.com",
            "wss://relay.example.com",
            "wss://relay.example.com/",
        ])
        XCTAssertEqual(list.kind, 10002)
        XCTAssertEqual(list.tags, [["r", "wss://relay.example.com", "write"]])
    }

    func testShowListLeavesOutDesktopVaults() {
        var config = HavenConfig()
        config.blastrRelays = ["wss://relay.primal.net", "wss://192.168.1.20:4869"]
        config.macRelayURL = "wss://mac.example.com"
        config.takeInDesktopVaultSlot(ownNpub: nil)
        XCTAssertTrue(config.writeRelays.contains("wss://mac.example.com"), "events still go to the Vault")
        XCTAssertEqual(config.showRelayListWriteRelays, ["wss://relay.primal.net"])
    }

    func testFallsBackWhenNothingPublicIsLeft() {
        var config = HavenConfig()
        config.blastrRelays = ["ws://192.168.1.20:4869"]
        XCTAssertEqual(config.showRelayListWriteRelays, HavenConfig.fallbackWriteRelays)
    }

    func testShowTemplatesUseTheFilteredList() {
        let show = PodcastEventBuilder.Show(title: "S", owner: String(repeating: "a", count: 64), guid: "g")
        let templates = ShowPublishFlow.showTemplates(show, signer: .ownKey,
                                                      writeRelays: ["wss://10.0.0.4", "wss://r.example"],
                                                      servers: [])
        let relayList = templates.first { $0.kind == 10002 }
        XCTAssertEqual(relayList?.tags, [["r", "wss://r.example", "write"]])
    }
}
