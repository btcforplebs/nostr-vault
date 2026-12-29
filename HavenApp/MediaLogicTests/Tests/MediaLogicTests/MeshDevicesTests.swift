import XCTest
@testable import MediaLogic

/// FIPS Mesh → My Devices: one list, kept in step with the settings that
/// already name a device (the Mac, the home vault, the browser page).
final class MeshDevicesTests: XCTestCase {
    private let mac = "npub1mac", home = "npub1home", page = "npub1page", moto = "npub1moto"

    // MARK: merged

    func testSettingsWithNoStoredEntryJoinTheListInRoleOrder() {
        let list = MeshDevicesLogic.merged(stored: [], macNpub: mac, homeVaultNpub: home, browserNpub: page)
        XCTAssertEqual(list.map(\.npub), [mac, home, page])
        XCTAssertEqual(list.map(\.role), [.mac, .homeVault, .browser])
        XCTAssertEqual(list.map(\.name), ["", "", ""])
    }

    func testStoredOrderAndNamesAreKept() {
        let stored = [
            MeshDevice(npub: moto, name: "Moto", role: .phone),
            MeshDevice(npub: mac, name: "Studio Mac", role: .mac),
        ]
        let list = MeshDevicesLogic.merged(stored: stored, macNpub: mac, homeVaultNpub: home, browserNpub: nil)
        XCTAssertEqual(list.map(\.npub), [moto, mac, home])
        XCTAssertEqual(list[1].displayName, "Studio Mac")
    }

    func testAStoredRoleWhoseSettingMovedOnIsDropped() {
        // The home vault was changed (or cleared) elsewhere: the old entry
        // must not stay in the list looking like the home vault.
        let stored = [MeshDevice(npub: "npub1old", name: "Old kiosk", role: .homeVault)]
        let cleared = MeshDevicesLogic.merged(stored: stored, macNpub: nil, homeVaultNpub: nil, browserNpub: nil)
        XCTAssertEqual(cleared, [])
        let moved = MeshDevicesLogic.merged(stored: stored, macNpub: nil, homeVaultNpub: home, browserNpub: nil)
        XCTAssertEqual(moved.map(\.npub), [home])
    }

    func testPhonesNeedNoSetting() {
        let stored = [MeshDevice(npub: moto, name: "", role: .phone)]
        XCTAssertEqual(MeshDevicesLogic.merged(stored: stored, macNpub: nil, homeVaultNpub: nil, browserNpub: nil), stored)
    }

    func testOneAddressIsListedOnce() {
        let stored = [
            MeshDevice(npub: moto, name: "A", role: .phone),
            MeshDevice(npub: moto, name: "B", role: .phone),
        ]
        let list = MeshDevicesLogic.merged(stored: stored, macNpub: nil, homeVaultNpub: nil, browserNpub: nil)
        XCTAssertEqual(list.map(\.name), ["A"])
    }

    // MARK: adding / removing

    func testAddingAKnownAddressChangesItInPlace() {
        let stored = [
            MeshDevice(npub: moto, name: "", role: .phone),
            MeshDevice(npub: mac, name: "", role: .mac),
        ]
        let out = MeshDevicesLogic.adding(MeshDevice(npub: moto, name: "Moto", role: .phone), to: stored)
        XCTAssertEqual(out.map(\.npub), [moto, mac])
        XCTAssertEqual(out[0].name, "Moto")
    }

    func testANewHomeVaultReplacesTheOldOneButPhonesAddUp() {
        let stored = [
            MeshDevice(npub: "npub1old", name: "", role: .homeVault),
            MeshDevice(npub: moto, name: "", role: .phone),
        ]
        let vault = MeshDevicesLogic.adding(MeshDevice(npub: home, name: "", role: .homeVault), to: stored)
        // The old vault stays one of your devices (HomeVaultSwitchTests).
        XCTAssertEqual(vault.map(\.npub), ["npub1old", moto, home])
        XCTAssertEqual(vault.map(\.role), [.phone, .phone, .homeVault])
        let mac2 = MeshDevicesLogic.adding(MeshDevice(npub: "npub1mac2", name: "", role: .mac), to: [MeshDevice(npub: mac, name: "", role: .mac)])
        XCTAssertEqual(mac2.map(\.npub), [mac, "npub1mac2"], "another Mac is another full copy (multi-Mac rules §4)")
        let page2 = MeshDevicesLogic.adding(MeshDevice(npub: "npub1page2", name: "", role: .browser), to: [MeshDevice(npub: page, name: "", role: .browser)])
        XCTAssertEqual(page2.map(\.npub), ["npub1page2"], "a new browser page still replaces the old one")
        let phones = MeshDevicesLogic.adding(MeshDevice(npub: "npub1ipad", name: "", role: .phone), to: stored)
        XCTAssertEqual(phones.count, 3)
    }

    // MARK: rolesNaming

    func testOneAddressThatIsTwoSettingsNamesBothRoles() {
        XCTAssertEqual(MeshDevicesLogic.rolesNaming(mac, macNpub: mac, homeVaultNpub: mac, browserNpub: page), [.mac, .homeVault])
        XCTAssertEqual(MeshDevicesLogic.rolesNaming(page, macNpub: mac, homeVaultNpub: mac, browserNpub: page), [.browser])
        XCTAssertEqual(MeshDevicesLogic.rolesNaming(moto, macNpub: mac, homeVaultNpub: home, browserNpub: nil), [])
    }

    /// The Mac that is also the home vault shows once; Remove must clear both
    /// settings or the row comes back under the other role (Tron, PR 974).
    func testRemovingAnAddressThatIsTwoSettingsLeavesNoRow() {
        let stored = [MeshDevice(npub: mac, name: "", role: .mac)]
        XCTAssertEqual(MeshDevicesLogic.merged(stored: stored, macNpub: mac, homeVaultNpub: mac, browserNpub: nil).map(\.role), [.mac])
        var sources: [MeshDeviceRole: String] = [.mac: mac, .homeVault: mac]
        for role in MeshDevicesLogic.rolesNaming(mac, macNpub: sources[.mac], homeVaultNpub: sources[.homeVault], browserNpub: nil) {
            sources[role] = nil
        }
        let after = MeshDevicesLogic.merged(
            stored: MeshDevicesLogic.removing(npub: mac, from: stored),
            macNpub: sources[.mac], homeVaultNpub: sources[.homeVault], browserNpub: nil
        )
        XCTAssertEqual(after, [])
    }

    func testRemoving() {
        let stored = [MeshDevice(npub: moto, name: "", role: .phone), MeshDevice(npub: mac, name: "", role: .mac)]
        XCTAssertEqual(MeshDevicesLogic.removing(npub: moto, from: stored).map(\.npub), [mac])
    }

    // MARK: status line

    func testStatusLine() {
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: false, running: true, inReach: 2, total: 3), "Off")
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: true, running: false, inReach: 0, total: 3), "On · starts when needed")
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: true, running: true, inReach: 0, total: 0), "On · no devices yet")
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: true, running: true, inReach: 3, total: 4), "On · 3 of 4 devices in reach")
    }

    func testMacStatusLine() {
        XCTAssertEqual(MeshDevicesLogic.macStatusLine(enabled: false, running: true, starting: false, inReach: 1, total: 2), "Off")
        XCTAssertEqual(MeshDevicesLogic.macStatusLine(enabled: true, running: false, starting: false, inReach: 0, total: 0), "On · no devices yet")
        XCTAssertEqual(MeshDevicesLogic.macStatusLine(enabled: true, running: false, starting: true, inReach: 0, total: 2), "Starting…")
        XCTAssertEqual(MeshDevicesLogic.macStatusLine(enabled: true, running: false, starting: false, inReach: 0, total: 2), "On · not running")
        XCTAssertEqual(MeshDevicesLogic.macStatusLine(enabled: true, running: true, starting: false, inReach: 1, total: 2), "On · 1 of 2 devices in reach")
    }

    func testInReachCountsOnlyListedDevices() {
        let list = [MeshDevice(npub: mac, name: "", role: .mac), MeshDevice(npub: moto, name: "", role: .phone)]
        XCTAssertEqual(MeshDevicesLogic.inReachCount(list, peers: [mac, "npub1stranger"]), 1)
    }

    // MARK: finder relays

    func testFinderRelayInput() {
        XCTAssertEqual(MeshDevicesLogic.normalizedFinderRelay("relay.example.com/"), "wss://relay.example.com")
        XCTAssertEqual(MeshDevicesLogic.normalizedFinderRelay(" wss://relay.example.com "), "wss://relay.example.com")
        XCTAssertEqual(MeshDevicesLogic.normalizedFinderRelay("ws://192.168.1.5:7777"), "ws://192.168.1.5:7777")
        XCTAssertNil(MeshDevicesLogic.normalizedFinderRelay("https://relay.example.com"))
        XCTAssertNil(MeshDevicesLogic.normalizedFinderRelay(""))
        XCTAssertNil(MeshDevicesLogic.normalizedFinderRelay("wss://"))
    }

    // MARK: config

    func testOldConfigLoadsWithNoDevicesAndThePublicPhotoDefault() throws {
        let config = try JSONDecoder().decode(HavenConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(config.meshDevices, [])
        XCTAssertEqual(config.photoDestination, .publicServer)
    }

    func testDevicesRoundTrip() throws {
        var config = HavenConfig()
        config.meshDevices = [MeshDevice(npub: moto, name: "Moto", role: .phone)]
        config.photoDestination = .both
        let back = try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(back.meshDevices, config.meshDevices)
        XCTAssertEqual(back.photoDestination, .both)
    }

    func testAnUnknownRoleDropsOnlyThatEntry() throws {
        let json = #"""
        {"relayPort": 4869, "meshDevices": [
            {"npub": "npub1moto", "name": "Moto", "role": "phone"},
            {"npub": "npub1x", "name": "", "role": "toaster"},
            {"npub": "npub1home", "name": "Pi", "role": "homeVault"}
        ], "meshPhotoDestination": "carrier-pigeon"}
        """#
        let config = try JSONDecoder().decode(HavenConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.relayPort, 4869)
        XCTAssertEqual(config.meshDevices, [
            MeshDevice(npub: moto, name: "Moto", role: .phone),
            MeshDevice(npub: home, name: "Pi", role: .homeVault),
        ])
        XCTAssertEqual(config.photoDestination, .publicServer)
    }

    func testAListThatIsNotAListLoadsEmpty() throws {
        let json = #"{"relayPort": 4869, "meshDevices": "nope"}"#
        let config = try JSONDecoder().decode(HavenConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.relayPort, 4869)
        XCTAssertEqual(config.meshDevices, [])
    }

    // MARK: macPageEngineOptions

    /// A Mac with no device listed reads pages and nothing else.
    func testThePageEngineReadsAndSharesNothing() throws {
        let opts = try XCTUnwrap(MeshDevicesLogic.macPageEngineOptions(devices: [], ownNpub: nil))
        XCTAssertEqual(Set(opts.keys), ["read_anyone", "relays", "public_seeds", "no_advert"],
                       "no own_devices, strangers_port, peers, lan or udp_port")
        for key in ["read_anyone", "public_seeds", "no_advert"] { XCTAssertEqual(opts[key] as? Bool, true, key) }
        let me = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
        XCTAssertNotNil(MeshDevicesLogic.macPageEngineOptions(devices: [MeshDevice(npub: me, name: "Me", role: .mac)], ownNpub: me), "only itself listed")
        XCTAssertNil(MeshDevicesLogic.macPageEngineOptions(devices: [MeshDevice(npub: me, name: "Phone", role: .phone)], ownNpub: nil))
    }

    // MARK: macEngineOptions

    func testTheMacEngineIsOpenToMyDevicesOnly() throws {
        let devices = [
            MeshDevice(npub: moto, name: "Moto", role: .phone),
            MeshDevice(npub: page, name: "", role: .browser),
            MeshDevice(npub: mac, name: "", role: .mac),
        ]
        let opts = try XCTUnwrap(MeshDevicesLogic.macEngineOptions(devices: devices, ownNpub: mac, relays: ["wss://a"], meshDoorPort: HavenConfig().meshPlainPort))
        XCTAssertEqual(opts["own_devices"] as? [String], [moto, page], "this Mac is never its own device")
        XCTAssertEqual(opts["relays"] as? [String], ["wss://a"])
        XCTAssertNil(opts["peers"])
        // Strangers come in through the seeds, capped, never through an offer.
        XCTAssertEqual(opts["public_seeds"] as? Bool, true)
        // Strangers get Haven's mesh door, never the relay port own devices get.
        let config = HavenConfig()
        XCTAssertEqual(opts["strangers_port"] as? Int, config.meshPlainPort)
        XCTAssertNotEqual(opts["strangers_port"] as? Int, config.relayPort)
        XCTAssertNil(opts["strangers"], "the old switch pointed strangers at the relay port")
        // A phone on the Mac's Wi-Fi links over the LAN, not a hairpin.
        XCTAssertEqual(opts["lan"] as? Bool, true)
        // A follow's photos are read through the seeds, with no dial: the
        // engine refuses (ERR_NOT_OWN) any vault outside My Devices without it.
        XCTAssertEqual(opts["read_anyone"] as? Bool, true)
        // No valid door port: the engine stays off rather than open strangers anywhere.
        XCTAssertNil(MeshDevicesLogic.macEngineOptions(devices: devices, ownNpub: mac, relays: [], meshDoorPort: 0))
    }

    func testTheMacListensOnTheBoxUdpPortUnlessOverridden() {
        let base: [String: Any] = ["lan": true]
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: nil)["udp_port"] as? Int, 47821)
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: 0)["udp_port"] as? Int, 0, "0 lets the OS pick")
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: 40000)["udp_port"] as? Int, 40000)
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: 70000)["udp_port"] as? Int, 47821, "not a port")
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: "x")["udp_port"] as? Int, 47821)
        XCTAssertEqual(MeshDevicesLogic.withMacUdpPort(base, override: nil)["lan"] as? Bool, true, "the rest is kept")
    }

    // MARK: kioskEngineOptions

    /// The iPhone kiosk (home vault) answers My Devices only, so the home IP
    /// goes to no one else; strangers get the mesh door, capped.
    func testTheKioskEngineIsOpenToMyDevicesOnly() throws {
        let kiosk = page // this phone's own mesh npub
        let devices = [
            MeshDevice(npub: moto, name: "Moto", role: .phone),
            MeshDevice(npub: mac, name: "", role: .mac),
            MeshDevice(npub: kiosk, name: "", role: .homeVault),
        ]
        let door = HavenConfig().meshPlainPort
        let opts = try XCTUnwrap(MeshDevicesLogic.kioskEngineOptions(devices: devices, ownNpub: kiosk, relays: ["wss://a"], meshDoorPort: door))
        XCTAssertEqual(opts["own_devices"] as? [String], [moto, mac], "the kiosk is never its own device")
        XCTAssertEqual(opts["strangers_port"] as? Int, door)
        XCTAssertNotEqual(opts["strangers_port"] as? Int, HavenConfig().relayPort)
        XCTAssertEqual(opts["public_seeds"] as? Bool, true)
        XCTAssertEqual(opts["lan"] as? Bool, true)
        // In own-devices mode the engine applies it to strangers only (#1025):
        // without it strangers had no total on a phone whose data may be metered.
        XCTAssertEqual(opts["max_serve_bytes"] as? Int64, 1 << 30)
        // While sharing, a follow's photos are read without a dial too (Tron, #1030 F2).
        XCTAssertEqual(opts["read_anyone"] as? Bool, true)
        // Middle server None: no seeds while sharing either (#1030 F3).
        let noSeeds = try XCTUnwrap(MeshDevicesLogic.kioskEngineOptions(devices: devices, ownNpub: kiosk, relays: [], meshDoorPort: door, seeds: false))
        XCTAssertEqual(noSeeds["public_seeds"] as? Bool, false)
        XCTAssertNil(opts["peers"])
    }

    func testKioskSendsWhatIsLeftOfTodayAndNeverZero() throws {
        let devices = [MeshDevice(npub: "npub1mac", name: "Mac", role: .mac)]
        let left = try XCTUnwrap(MeshDevicesLogic.kioskEngineOptions(devices: devices, ownNpub: "npub1kiosk", relays: [], meshDoorPort: 4869, serveBytes: 300 << 20))
        XCTAssertEqual(left["max_serve_bytes"] as? Int64, 300 << 20)
        let spent = try XCTUnwrap(MeshDevicesLogic.kioskEngineOptions(devices: devices, ownNpub: "npub1kiosk", relays: [], meshDoorPort: 4869, serveBytes: 0))
        XCTAssertEqual(spent["max_serve_bytes"] as? Int64, 1)
    }

    /// Never an open kiosk: with no other device listed it does not start.
    func testNoDevicesMeansTheKioskDoesNotStart() {
        XCTAssertNil(MeshDevicesLogic.kioskEngineOptions(devices: [], ownNpub: page, relays: [], meshDoorPort: 3356))
        let onlySelf = [MeshDevice(npub: page, name: "", role: .homeVault)]
        XCTAssertNil(MeshDevicesLogic.kioskEngineOptions(devices: onlySelf, ownNpub: page, relays: [], meshDoorPort: 3356))
        let devices = [MeshDevice(npub: moto, name: "", role: .phone)]
        XCTAssertNil(MeshDevicesLogic.kioskEngineOptions(devices: devices, ownNpub: page, relays: [], meshDoorPort: 0))
    }

    // MARK: clientEngineOptions

    /// A reading phone answers My Devices only, and reads anyone else's vault
    /// without a dial, so that vault never gets its address. Before, the
    /// client engine started open: anyone who knew its npub got an answer
    /// with its public and LAN address.
    func testTheClientEngineAnswersMyDevicesOnly() {
        let phone = page // this phone
        let devices = [
            MeshDevice(npub: mac, name: "", role: .mac),
            MeshDevice(npub: phone, name: "", role: .phone),
            MeshDevice(npub: mac, name: "again", role: .mac),
        ]
        let opts = MeshDevicesLogic.clientEngineOptions(devices: devices, ownNpub: phone, relays: ["wss://a"], seeds: true)
        XCTAssertEqual(opts["own_devices"] as? [String], [mac])
        XCTAssertEqual(opts["read_anyone"] as? Bool, true)
        XCTAssertEqual(opts["public_seeds"] as? Bool, true, "anyone else is reached through the seeds")
        XCTAssertNil(opts["strangers_port"], "a reading phone serves no strangers")
        XCTAssertNil(opts["peers"])
    }

    /// With no devices it is still not open: the engine answers no one.
    func testTheClientEngineIsNeverOpen() {
        let none = MeshDevicesLogic.clientEngineOptions(devices: [], ownNpub: page, relays: [], seeds: true)
        XCTAssertEqual(none["own_devices"] as? [String], [])
        XCTAssertEqual(none["read_anyone"] as? Bool, true)
        // Middle server None: no seeds, still closed.
        let noSeeds = MeshDevicesLogic.clientEngineOptions(devices: [], ownNpub: page, relays: [], seeds: false)
        XCTAssertEqual(noSeeds["public_seeds"] as? Bool, false)
        XCTAssertEqual(noSeeds["read_anyone"] as? Bool, true)
    }

    // MARK: engineAfterDevicesChange (NIP-F1 revoke)

    /// A stolen phone removed from My Devices must stop reaching the kiosk
    /// now, not at the next kiosk start: its engine keeps the old list.
    func testRemovingADeviceRestartsTheKiosk() {
        let before = [MeshDevice(npub: moto, name: "Moto", role: .phone), MeshDevice(npub: mac, name: "", role: .mac)]
        let after = [MeshDevice(npub: mac, name: "", role: .mac)]
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: after, ownNpub: home, kiosk: true, client: false), .restartKiosk)
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: after, ownNpub: home, kiosk: true, client: true), .restartKiosk)
    }

    func testRemovingADeviceStopsTheClientEngine() {
        let before = [MeshDevice(npub: moto, name: "Moto", role: .phone), MeshDevice(npub: mac, name: "", role: .mac)]
        let after = [MeshDevice(npub: mac, name: "", role: .mac)]
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: after, ownNpub: page, kiosk: false, client: true), .stopClient)
    }

    func testAnUnchangedListLeavesTheEngineAlone() {
        let before = [MeshDevice(npub: moto, name: "Moto", role: .phone), MeshDevice(npub: page, name: "", role: .phone)]
        // A rename, or this phone's own entry going, leaves own_devices as it was.
        let renamed = [MeshDevice(npub: moto, name: "Lost Moto", role: .phone), MeshDevice(npub: page, name: "", role: .phone)]
        let selfGone = [MeshDevice(npub: moto, name: "Moto", role: .phone)]
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: renamed, ownNpub: page, kiosk: true, client: false), .keep)
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: selfGone, ownNpub: page, kiosk: true, client: false), .keep)
        // Nothing running: the next start reads the new list anyway.
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: before, after: selfGone, ownNpub: nil, kiosk: false, client: false), .keep)
    }

    func testNoDevicesMeansTheMacEngineStaysOff() {
        // An empty own_devices would open the engine to anyone.
        XCTAssertNil(MeshDevicesLogic.macEngineOptions(devices: [], ownNpub: nil, relays: [], meshDoorPort: 3356))
        let onlySelf = [MeshDevice(npub: mac, name: "", role: .mac)]
        XCTAssertNil(MeshDevicesLogic.macEngineOptions(devices: onlySelf, ownNpub: mac, relays: [], meshDoorPort: 3356))
    }

    func testTheMacEngineFallsBackToTheDefaultFinderRelays() throws {
        let opts = try XCTUnwrap(MeshDevicesLogic.macEngineOptions(devices: [MeshDevice(npub: moto, name: "", role: .phone)], ownNpub: nil, relays: [], meshDoorPort: 3356))
        XCTAssertEqual(opts["relays"] as? [String], MeshDevicesLogic.defaultFinderRelays)
    }

    // MARK: MeshPublicBootstrap

    /// FIPS Node's vectors (fips-apple NodeConfigTests.testPicksMatchAndroid),
    /// so NV's mesh peers with the same two nodes FIPS Node would.
    func testPublicBootstrapPicksMatchFipsNode() {
        let vectors: [(String, [String])] = [
            ("npub10ajq0000000000000000000000000000000000000000000000000agnk", ["test-us02", "test-uk01"]),
            ("npub1emh5ltshpq4fc304pm8gl7pxtfmpqqgz2xcm8kqm4mxwlde7zupqgrma73", ["test-us03", "test-us01"]),
            ("npub1ecatyvt2k84z3kc5w69ksa0tyxx0m9avlxwy5sxftz3rum7unw9q07hcuf", ["test-us02", "test-us04"]),
            ("npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq", ["test-us03", "test-uk01"]),
        ]
        for (npub, want) in vectors {
            XCTAssertEqual(MeshPublicBootstrap.pick(ownNpub: npub).map(\.name), want, npub)
        }
        XCTAssertEqual(Set(MeshPublicBootstrap.recommended.map(\.npub)).count, 7)
    }

    func testPublicBootstrapJoinsTheSeedsOnly() throws {
        let me = "npub1emh5ltshpq4fc304pm8gl7pxtfmpqqgz2xcm8kqm4mxwlde7zupqgrma73"
        let picks = MeshPublicBootstrap.pick(ownNpub: me).map(\.npub)
        let client = MeshDevicesLogic.clientEngineOptions(devices: [MeshDevice(npub: moto, name: "", role: .phone)], ownNpub: me, relays: ["wss://a"], seeds: true)
        let on = MeshPublicBootstrap.applied(to: client, ownNpub: me)
        XCTAssertEqual(on["peers"] as? [String], picks)
        XCTAssertEqual(on["relays"] as? [String], ["wss://a"] + MeshPublicBootstrap.advertRelays)
        XCTAssertEqual(on["own_devices"] as? [String], [moto], "picks are never own devices")
        // Applying twice adds nothing.
        let twice = MeshPublicBootstrap.applied(to: on, ownNpub: me)
        XCTAssertEqual(twice["peers"] as? [String], picks)
        XCTAssertEqual(twice["relays"] as? [String], on["relays"] as? [String])
        // Middle server None: no public nodes at all.
        let off = MeshDevicesLogic.clientEngineOptions(devices: [], ownNpub: me, relays: ["wss://a"], seeds: false)
        XCTAssertNil(MeshPublicBootstrap.applied(to: off, ownNpub: me)["peers"])
        XCTAssertNil(MeshPublicBootstrap.applied(to: [:], ownNpub: me)["peers"])
        // No mesh npub yet: nothing changes.
        XCTAssertNil(MeshPublicBootstrap.applied(to: client, ownNpub: nil)["peers"])
        // The Mac's options join the seeds: the picks come with them.
        let mac = try XCTUnwrap(MeshDevicesLogic.macEngineOptions(devices: [MeshDevice(npub: moto, name: "", role: .phone)], ownNpub: me, relays: [], meshDoorPort: 3356))
        let macOn = MeshPublicBootstrap.applied(to: mac, ownNpub: me)
        XCTAssertEqual(macOn["peers"] as? [String], picks)
        XCTAssertEqual(macOn["relays"] as? [String], MeshDevicesLogic.defaultFinderRelays + MeshPublicBootstrap.advertRelays)
    }
}
