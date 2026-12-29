import XCTest
@testable import MediaLogic

/// "Add a device" turned the mesh on, and Cancel left it on.
final class MeshForPairingTests: XCTestCase {
    func testCancelTurnsItOffAgain() {
        var pairing = MeshForPairing()
        XCTAssertTrue(pairing.opens(meshOn: false))
        XCTAssertTrue(pairing.closes(meshOn: true))
        XCTAssertFalse(pairing.closes(meshOn: true), "only once")
    }

    func testAMeshThatWasOnStaysOn() {
        var pairing = MeshForPairing()
        XCTAssertFalse(pairing.opens(meshOn: true))
        XCTAssertFalse(pairing.closes(meshOn: true))
    }

    func testALinkedDeviceKeepsItOn() {
        var pairing = MeshForPairing()
        XCTAssertTrue(pairing.opens(meshOn: false))
        pairing.didLink()
        XCTAssertFalse(pairing.closes(meshOn: true))
        // The next try starts over.
        XCTAssertTrue(pairing.opens(meshOn: false))
        XCTAssertTrue(pairing.closes(meshOn: true))
    }

    func testAlreadyTurnedOffIsLeftAlone() {
        var pairing = MeshForPairing()
        XCTAssertTrue(pairing.opens(meshOn: false))
        XCTAssertFalse(pairing.closes(meshOn: false))
    }

    func testTheDevicesPageUsesIt() throws {
        let page = try source("Views/Devices/DevicesPage.swift")
        XCTAssertTrue(page.contains("if pairing.opens(meshOn: meshOn) { mesh.setEnabled(true) }"))
        XCTAssertTrue(page.contains("if pairing.closes(meshOn: meshOn) { mesh.setEnabled(false) }"))
        XCTAssertTrue(page.contains("PairDeviceView(onLinked: { pairing.didLink() })"))
        XCTAssertTrue(try source("Views/Pairing/PairDeviceFlow.swift")
            .contains(".onReceive(flow.$step) { if case .linked = $0 { onLinked() } }"))
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
