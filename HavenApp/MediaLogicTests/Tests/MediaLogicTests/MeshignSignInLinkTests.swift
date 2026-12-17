import XCTest
@testable import MediaLogic

final class MeshignSignInLinkTests: XCTestCase {
    let client = String(repeating: "cd", count: 32)
    let signer = String(repeating: "ab", count: 32)
    let node = "npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"

    func testConnectURL() {
        XCTAssertEqual(MeshignSignInLink.connectURL(clientPubkey: client)?.absoluteString,
                       "meshign://connect?client=\(client)&name=Nostr%20Vault&return=nostrvault%3A%2F%2Fsigner")
        XCTAssertNil(MeshignSignInLink.connectURL(clientPubkey: "nope"))
        XCTAssertNil(MeshignSignInLink.connectURL(clientPubkey: client.uppercased()))
    }

    func testReturnTakesOneFipsLink() {
        let link = "bunker://\(signer)?fips=\(node)&fips_port=4846&secret=s1"
        let enc = FipsNodePairingLogic.strict(link)
        XCTAssertEqual(MeshignSignInLink.bunkerLink(from: URL(string: "nostrvault://signer?link=\(enc)")!), link)
        XCTAssertNil(MeshignSignInLink.bunkerLink(from: URL(string: "nostrvault://signer?link=\(enc)&link=\(enc)")!), "two links")
        let relay = FipsNodePairingLogic.strict("bunker://\(signer)?relay=wss://r.example&secret=s")
        XCTAssertNil(MeshignSignInLink.bunkerLink(from: URL(string: "nostrvault://signer?link=\(relay)")!), "relay link")
        XCTAssertNil(MeshignSignInLink.bunkerLink(from: URL(string: "nostrvault://signer-return")!))
        XCTAssertFalse(MeshignSignInLink.isReturn(URL(string: "nostrvault://signer-return")!))
    }
}
