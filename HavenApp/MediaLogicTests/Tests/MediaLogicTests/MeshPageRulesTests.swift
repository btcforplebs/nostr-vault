import XCTest
@testable import MediaLogic

/// When Nostr Vault's built-in node opens a `.fips` page, and when a page may
/// open one (Logen and Tron's review, 2026-12-22).
final class MeshPageRulesTests: XCTestCase {
    private let real = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private let other = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: R4, which node reads the page

    private func onPhone(_ node: FipsNodePresence, paired: Bool = false, port: Int, appOpen: Bool = true) async -> MeshPageRoute {
        await .onPhone(paired: paired, port: port, node: { node }, appOpen: { appOpen })
    }

    private func expect(_ got: MeshPageRoute, _ want: MeshPageRoute, _ note: String = "", line: UInt = #line) {
        XCTAssertEqual(got, want, note, line: line)
    }

    func testTheBuiltInNodeOpensPagesOnlyWhenFipsNodeIsNotInstalled() async {
        let on = FipsNodeLinkLogic.State.connected(npub: real, address: "fd33::1")
        XCTAssertEqual(FipsNodePresence.of(installed: true, link: on), .running)
        expect(await onPhone(.running, port: 80), .fipsNode, "port 80 too")
        expect(await onPhone(.running, port: 8080), .fipsNode)
        // Installed but not usable: said, never a silent fallback.
        let blocks: [(FipsNodeLinkLogic.State, MeshPageBlock)] = [
            (.off, .turnOnFipsNode), (.stopped, .turnOnFipsNode), (.unknown, .turnOnFipsNode),
            (.noTunnel, .fipsNodeStarting), (.tooOld, .updateFipsNode), (.notYours(other), .otherFipsNode),
        ]
        for (link, why) in blocks {
            let node = FipsNodePresence.of(installed: true, link: link)
            for port in [80, 8080] {
                expect(await onPhone(node, port: port), .blocked(why), "\(link) \(port)")
            }
        }
        // Not installed: the built-in node, app on screen. Whatever answered on loopback.
        for link in [on, .off, .notYours(other)] {
            XCTAssertEqual(FipsNodePresence.of(installed: false, link: link), .notInstalled)
        }
        expect(await onPhone(.notInstalled, port: 80), .builtIn)
        expect(await onPhone(.notInstalled, port: 80, appOpen: false), .blocked(.appNotOpen))
        expect(await onPhone(.notInstalled, port: 8080), .builtIn, "any port")
        expect(await onPhone(.notInstalled, port: 8080, appOpen: false), .blocked(.appNotOpen))
    }

    func testAPairedDeviceOnPort80AlwaysUsesTheBuiltInNode() async {
        let nodes: [FipsNodePresence] = [.running, .installedNotReady(.off), .installedNotReady(.notYours(other)), .notInstalled]
        for node in nodes {
            expect(await onPhone(node, paired: true, port: 80), .builtIn, "\(node)")
            expect(await onPhone(node, paired: true, port: 80, appOpen: false), .blocked(.appNotOpen), "\(node)")
        }
        // Its other ports follow the table.
        expect(await onPhone(.running, paired: true, port: 8080), .fipsNode)
        expect(await onPhone(.installedNotReady(.off), paired: true, port: 8080), .blocked(.turnOnFipsNode))
        expect(await onPhone(.notInstalled, paired: true, port: 8080), .builtIn)
    }

    func testOneLostHelloIsNotANodeThatIsOff() {
        XCTAssertTrue(FipsNodePresence.worthAskingAgain(.off))
        XCTAssertTrue(FipsNodePresence.worthAskingAgain(.noTunnel))
        XCTAssertFalse(FipsNodePresence.worthAskingAgain(.stopped), "the node itself said so")
        XCTAssertFalse(FipsNodePresence.worthAskingAgain(.notYours(real)))
    }

    func testTheMacUsesItsOwnNodeUnlessFipsNodeIsLinked() {
        XCTAssertEqual(MeshPageRoute.onMac(linked: false, port: 80), .builtIn)
        XCTAssertEqual(MeshPageRoute.onMac(linked: true, port: 80), .builtIn)
        XCTAssertEqual(MeshPageRoute.onMac(linked: true, port: 8080), .fipsNode)
        XCTAssertEqual(MeshPageRoute.onMac(linked: false, port: 8080), .builtIn)
    }

    // MARK: R2, a page opening a site

    private func verdict(_ to: String, from: String?, link: Bool = true, touched: Bool = true, own: Set<String> = []) -> MeshPageRules.Verdict {
        MeshPageRules.verdict(to: url(to), from: from.map(url), byLink: link, touched: touched, ownDevices: own)
    }

    func testAnotherSiteNeedsATouchAndAYes() {
        XCTAssertEqual(verdict("nvfips://\(real)/a", from: "nvfips://\(real)/", link: false, touched: false), .open, "its own site")
        for from in [nil, "https://example.com/", "nvfips://\(other)/", "nvfips://\(real):8080/"] {
            XCTAssertEqual(verdict("nvfips://\(real)/", from: from), .ask, "\(from ?? "nothing")")
            XCTAssertEqual(verdict("nvfips://\(real)/", from: from, touched: false), .drop, "a page's own click")
            XCTAssertEqual(verdict("nvfips://\(real)/", from: from, link: false), .drop, "a script or a redirect")
        }
    }

    func testMyDevicesOnAnotherPortOpenOnlyWhenTyped() {
        XCTAssertEqual(verdict("nvfips://\(real):8080/", from: "https://example.com/", own: [real]), .mustType)
        XCTAssertEqual(verdict("nvfips://\(real):8080/", from: "nvfips://\(real)/", own: [real]), .mustType)
        XCTAssertEqual(verdict("nvfips://\(real)/", from: "https://example.com/", own: [real]), .ask)
        XCTAssertEqual(verdict("nvfips://\(real):8080/b", from: "nvfips://\(real):8080/", own: [real]), .open)
        XCTAssertEqual(verdict("nvfips://\(real):8080/", from: nil, touched: false, own: [real]), .drop, "no question without a tap")
    }

    func testATouchCountsForAMoment() {
        XCTAssertTrue(MeshPageRules.isTouch(at: 10, now: 10.2))
        XCTAssertFalse(MeshPageRules.isTouch(at: 10, now: 14))
        XCTAssertFalse(MeshPageRules.isTouch(at: nil, now: 1))
    }

    func testASentRequestOnAnotherPortIsNeverRepeated() {
        let port = url("nvfips://\(real):8080/")
        XCTAssertFalse(MeshPageRules.mayAskAgain(port, sent: true))
        XCTAssertTrue(MeshPageRules.mayAskAgain(port, sent: false))
        XCTAssertTrue(MeshPageRules.mayAskAgain(url("nvfips://\(real)/"), sent: true))
    }

    // MARK: R3, the ad

    func testNoAdWithNoPairedDevice() {
        func quiet(_ devices: [MeshDevice], browser: Bool = false) -> Bool {
            let options = MeshDevicesLogic.clientEngineOptions(devices: devices, ownNpub: other, relays: [], seeds: true)
            return FipsMeshServiceAdvert.applied(to: options, browserRelay: browser)["no_advert"] as? Bool == true
        }
        XCTAssertTrue(quiet([]))
        XCTAssertTrue(quiet([MeshDevice(npub: other, name: "", role: .phone)]), "this phone alone is no paired device")
        XCTAssertFalse(quiet([MeshDevice(npub: real, name: "", role: .mac)]), "a paired device finds this phone by the ad")
        XCTAssertFalse(quiet([], browser: true))
    }
}
