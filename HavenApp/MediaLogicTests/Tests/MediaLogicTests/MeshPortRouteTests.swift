import XCTest
@testable import MediaLogic

/// A `.fips` site on a port other than 80 is read from its own fd address
/// through FIPS Node's tunnel, never from whatever a resolver answers.
final class MeshPortRouteTests: XCTestCase {
    private let real = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private let own = "fd33:1e92:fecc:90ef:1c96:ae8c:463a:fe6e"

    private func url(_ s: String) -> URL { URL(string: s)! }

    func testOnlyTheNpubsOwnAddressIsDialed() {
        XCTAssertEqual(FipsNodeRouteLogic.fipsAddress(npub: real), own, "FIPS Node's DNS answered this on 2026-12-20")
        XCTAssertEqual(MeshPortRoute.verifiedAddress(npub: real, answers: [own]), own)
        XCTAssertEqual(MeshPortRoute.verifiedAddress(npub: real, answers: ["2001:db8::1", own]), own)
        XCTAssertNil(MeshPortRoute.verifiedAddress(npub: real, answers: []), "no answer, no load")
        XCTAssertNil(MeshPortRoute.verifiedAddress(npub: real, answers: ["fd00::1", "64:ff9b::1.2.3.4"]),
                     "a resolver that isn't FIPS Node's")
        XCTAssertNil(MeshPortRoute.verifiedAddress(npub: "npub1notreal", answers: [own]))
    }

    func testTheRequestGoesToTheLiteralAddressOnTheSitesPort() {
        let viewer = url("nvfips://\(real):4881/fips/a?b=1#top")
        XCTAssertEqual(MeshPortRoute.requestURL(forViewer: viewer, address: own)?.absoluteString,
                       "http://[\(own)]:4881/fips/a?b=1", "no name for iOS to route, no fragment")
        XCTAssertEqual(MeshPortRoute.requestURL(forViewer: url("nvfips://\(real):8080"), address: own)?.absoluteString,
                       "http://[\(own)]:8080/")
        XCTAssertEqual(MeshPortRoute.requestURL(forViewer: url("nvfips://\(real)/a?b"), address: own)?.absoluteString,
                       "http://[\(own)]/a?b", "port 80 through FIPS Node, when it runs")
        XCTAssertNil(MeshPortRoute.requestURL(forViewer: url("http://\(real).fips:4881/"), address: own), "viewer URLs only")
        XCTAssertNil(MeshPortRoute.requestURL(forViewer: viewer, address: "2001:db8::1"), "never off the mesh")
        XCTAssertNil(MeshPortRoute.requestURL(forViewer: viewer, address: "fd7a:115c:a1e0::1"), "not Tailscale")
        XCTAssertNil(MeshPortRoute.requestURL(forViewer: viewer, address: "\(own)%utun4"))
        XCTAssertEqual(FipsURL.hostHeader(forViewer: viewer), "\(real).fips:4881", "the site's own name in Host")
    }
}
