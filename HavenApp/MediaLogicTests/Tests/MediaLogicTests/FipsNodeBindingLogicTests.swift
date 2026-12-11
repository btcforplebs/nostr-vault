import XCTest
@testable import MediaLogic

/// FIPS Node bindings (NV FIPS Node P2): the shape this device signs with its
/// mesh key, re-binding when FIPS Node's npub changes, and a paired device's
/// node key reaching the engine's own_devices and the relay's paired set
/// (mixed pair). The signature checks are haven-go's (mesh_node_binding_test.go).
final class FipsNodeBindingLogicTests: XCTestCase {
    private typealias Record = FipsNodeBindingLogic.Record
    private let phone = "npub1phone"
    private let mac = "npub1mac"
    private let nodeA = "npub1nodea"
    private let nodeB = "npub1nodeb"

    func testTheBindingNamesOnlyTheNode() {
        XCTAssertEqual(FipsNodeBindingLogic.kind, 30078)
        XCTAssertEqual(FipsNodeBindingLogic.tags(node: nodeA), [["d", "nostrvault/fips-node-binding"], ["node", nodeA]])
        let filter = FipsNodeBindingLogic.filter(authors: ["ab"])
        XCTAssertEqual(filter["kinds"] as? [Int], [30078])
        XCTAssertEqual(filter["authors"] as? [String], ["ab"])
        XCTAssertEqual(filter["#d"] as? [String], ["nostrvault/fips-node-binding"])
    }

    func testANewNodeNpubNeedsANewBinding() {
        XCTAssertTrue(FipsNodeBindingLogic.needsNewBinding(own: nil, node: nodeA))
        let own = Record(node: nodeA, event: "{}", at: 1)
        XCTAssertFalse(FipsNodeBindingLogic.needsNewBinding(own: own, node: nodeA), "same node: send the old one again")
        XCTAssertTrue(FipsNodeBindingLogic.needsNewBinding(own: own, node: nodeB), "FIPS Node reset or reinstalled")
    }

    func testTheNewestBindingWinsAndAnUnpairedDevicesGoes() {
        let old = Record(node: nodeA, event: "a", at: 10)
        let new = Record(node: nodeB, event: "b", at: 20)
        let rebound = FipsNodeBindingLogic.merged([phone: old], fetched: [phone: new], devices: [phone])
        XCTAssertEqual(rebound[phone], new)
        let stale = FipsNodeBindingLogic.merged([phone: new], fetched: [phone: old], devices: [phone])
        XCTAssertEqual(stale[phone], new, "a slow relay's older binding never undoes a newer one")
        XCTAssertTrue(FipsNodeBindingLogic.merged([phone: new], fetched: [:], devices: [mac]).isEmpty)
    }

    func testAMixedPairReachesOwnDevicesAndThePairedSet() throws {
        let devices = [MeshDevice(npub: phone, name: "iPhone", role: .phone), MeshDevice(npub: mac, name: "", role: .mac)]
        let attached = FipsNodeBindingLogic.attach(devices, records: [phone: Record(node: nodeA, event: "{\"k\":1}", at: 1)])
        XCTAssertEqual(attached[0].node, nodeA)
        XCTAssertNil(attached[1].node)
        XCTAssertEqual(MeshDevicesLogic.ownDevices(attached, ownNpub: mac), [phone, nodeA])
        XCTAssertEqual(MeshDevicesLogic.ownDevices(attached, ownNpub: "npub1self"), [phone, mac, nodeA])
        let set = try XCTUnwrap(MeshKeyAuth.deviceSet(selfNpub: mac, devices: attached))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(set.utf8)) as? [String: Any])
        let list = try XCTUnwrap(body["devices"] as? [[String: String]])
        XCTAssertEqual(list.first?["binding"], "{\"k\":1}")
        // A rebinding changes own_devices, so the engine restarts with it.
        let rebound = FipsNodeBindingLogic.attach(devices, records: [phone: Record(node: nodeB, event: "{}", at: 2)])
        XCTAssertEqual(MeshDevicesLogic.engineAfterDevicesChange(before: attached, after: rebound, ownNpub: mac, kiosk: true, client: false), .restartKiosk)
        XCTAssertFalse(MeshDevicesLogic.ownDevices(rebound, ownNpub: mac).contains(nodeA))
    }

    func testAClaimedTwiceOrListedNodeIsAttachedToNone() {
        let devices = [MeshDevice(npub: phone, name: "", role: .phone), MeshDevice(npub: mac, name: "", role: .mac)]
        let shared = FipsNodeBindingLogic.attach(devices, records: [phone: Record(node: nodeA, event: "", at: 1), mac: Record(node: nodeA, event: "", at: 1)])
        XCTAssertTrue(shared.allSatisfy { $0.node == nil })
        let listed = FipsNodeBindingLogic.attach(devices, records: [phone: Record(node: mac, event: "", at: 1)])
        XCTAssertNil(listed[0].node)
    }

    func testTheBindingIsNeverSavedWithMyDevices() throws {
        var device = MeshDevice(npub: phone, name: "iPhone", role: .phone)
        device.node = nodeA
        device.binding = "{}"
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(device), encoding: .utf8))
        XCTAssertFalse(json.contains("node") || json.contains("binding"))
        XCTAssertEqual(try JSONDecoder().decode(MeshDevice.self, from: Data(json.utf8)).npub, phone)
    }

    /// Tron, #3498: the CodingKeys that leave the binding out must keep every saved field.
    func testEverySavedFieldStillRoundTrips() throws {
        var device = MeshDevice(npub: mac, name: "Studio", role: .mac)
        device.domain = "vault.example.com"
        device.node = nodeA
        let back = try JSONDecoder().decode(MeshDevice.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(back.domain, "vault.example.com")
        XCTAssertEqual(back.name, "Studio")
        XCTAssertEqual(back.role, .mac)
        XCTAssertNil(back.node)
    }
}
