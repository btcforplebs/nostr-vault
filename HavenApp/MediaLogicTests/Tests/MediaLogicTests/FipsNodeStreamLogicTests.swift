import XCTest
@testable import MediaLogic

final class FipsNodeStreamLogicTests: XCTestCase {
    let tok = "0123456789abcdef0123456789abcdef"

    func testRewriteTakesTheTokenOffThePath() {
        let head = Data("GET /\(tok) HTTP/1.1\r\nHost: 127.0.0.1:5\r\nUpgrade: websocket\r\n\r\n".utf8)
        XCTAssertEqual(String(decoding: FipsNodeStreamLogic.rewrite(head: head, token: tok)!, as: UTF8.self),
                       "GET / HTTP/1.1\r\nHost: 127.0.0.1:5\r\nUpgrade: websocket\r\n\r\n")
        let sub = Data("GET /\(tok)/x?y=1 HTTP/1.1\r\n\r\n".utf8)
        XCTAssertEqual(String(decoding: FipsNodeStreamLogic.rewrite(head: sub, token: tok)!, as: UTF8.self), "GET /x?y=1 HTTP/1.1\r\n\r\n")
    }

    func testAnotherLocalAppGetsNothing() {
        for bad in ["GET / HTTP/1.1\r\n\r\n", "GET /\(tok)x HTTP/1.1\r\n\r\n", "POST /\(tok) HTTP/1.1\r\n\r\n",
                    "GET /\(tok.uppercased()) HTTP/1.1\r\n\r\n", "GET /\(tok) SPDY\r\n\r\n", "garbage"] {
            XCTAssertNil(FipsNodeStreamLogic.rewrite(head: Data(bad.utf8), token: tok), bad)
        }
    }

    func testProofAndURL() {
        XCTAssertTrue(FipsNodeStreamLogic.proofOK(Data("ffeeddccbbaa99887766554433221100\n".utf8), proof: "ffeeddccbbaa99887766554433221100"))
        XCTAssertFalse(FipsNodeStreamLogic.proofOK(Data("ffeeddccbbaa99887766554433221101\n".utf8), proof: "ffeeddccbbaa99887766554433221100"))
        XCTAssertEqual(FipsNodeStreamLogic.websocketURL(port: 5555, token: tok), "ws://127.0.0.1:5555/\(tok)")
    }
}
