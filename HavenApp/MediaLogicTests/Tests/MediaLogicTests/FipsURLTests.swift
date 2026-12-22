import XCTest
@testable import MediaLogic

/// The in-app browser's `.fips` addresses: what opens over the mesh, what
/// opens on the web, and that a `.fips` URL never falls through to DNS.
final class FipsURLTests: XCTestCase {
    // A random string in the npub charset, not a real account.
    private let npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private let base = URL(string: "http://127.0.0.1:41234/abcdef0123456789")!

    private func url(_ s: String) -> URL { URL(string: s)! }

    func testFipsHostsAreRecognisedWhateverTheName() {
        XCTAssertTrue(FipsURL.isFipsHost("\(npub).fips"))
        XCTAssertTrue(FipsURL.isFipsHost("\(npub.uppercased()).FIPS"))
        XCTAssertTrue(FipsURL.isFipsHost("site.fips"), "a hosts-file name is still .fips: it must not reach DNS")
        XCTAssertTrue(FipsURL.isFipsHost("\(npub).fips."))
        XCTAssertFalse(FipsURL.isFipsHost("fips.example.com"))
        XCTAssertFalse(FipsURL.isFipsHost("example.fipsx"))
        XCTAssertFalse(FipsURL.isFipsHost(nil))
        XCTAssertEqual(FipsURL.npub(inFipsHost: "\(npub).fips"), npub)
        XCTAssertEqual(FipsURL.npub(inFipsHost: "\(npub.uppercased()).Fips"), npub)
        XCTAssertNil(FipsURL.npub(inFipsHost: "site.fips"))
        XCTAssertNil(FipsURL.npub(inFipsHost: "\(npub.dropLast()).fips"), "a truncated npub is not one")
    }

    func testASiteMapsToTheViewerAndBack() {
        let site = url("http://\(npub).fips/blog/a%20b.html?x=1&y=%2F#top")
        let viewer = FipsURL.viewerURL(forSite: site)
        XCTAssertEqual(viewer?.absoluteString, "nvfips://\(npub)/blog/a%20b.html?x=1&y=%2F#top")
        XCTAssertEqual(viewer.flatMap(FipsURL.siteURL(forViewer:)), site)
        XCTAssertEqual(FipsURL.viewerURL(forSite: url("http://\(npub).fips"))?.absoluteString, "nvfips://\(npub)/")
        XCTAssertEqual(FipsURL.viewerURL(forSite: url("https://\(npub).fips/a"))?.absoluteString, "nvfips://\(npub)/a",
                       "https is read as http: the mesh session is the encryption")
        XCTAssertEqual(FipsURL.viewerURL(forSite: url("http://\(npub).fips:80/a"))?.absoluteString, "nvfips://\(npub)/a")
        XCTAssertEqual(FipsURL.viewerURL(forSite: url("http://user:pw@\(npub).fips/"))?.absoluteString, "nvfips://\(npub)/")
    }

    func testOnlyNpubHostsMap() {
        XCTAssertNil(FipsURL.viewerURL(forSite: url("http://site.fips/")))
        XCTAssertNil(FipsURL.viewerURL(forSite: url("http://example.com/")))
        XCTAssertNil(FipsURL.viewerURL(forSite: url("ftp://\(npub).fips/")))
        XCTAssertNil(FipsURL.npub(inViewer: url("nvfips://example.com/")))
        XCTAssertNil(FipsURL.siteURL(forViewer: url("https://\(npub).fips/")))
    }

    /// Any port on an npub's `.fips` host (Logen 2026-12-15), still mesh-only.
    func testAnyPortOnAnNpubFipsHostOpensOverTheMesh() {
        let real = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
        let site = url("http://\(real).fips:4881/fips/")
        guard case .mesh(let viewer) = FipsURL.route(site, inApp: false) else {
            return XCTFail("a .fips site on port 4881 opens over the mesh")
        }
        XCTAssertEqual(viewer.absoluteString, "nvfips://\(real):4881/fips/")
        XCTAssertEqual(FipsURL.siteURL(forViewer: viewer), site, "the bar shows the port")
        XCTAssertEqual(FipsURL.hostHeader(forViewer: viewer), "\(real).fips:4881")
        XCTAssertEqual(FipsURL.navigation(to: site, isMainFrame: true, fromMesh: true), .load(viewer))
        XCTAssertEqual(FipsURL.typedURL("\(real).fips:4881/fips/"), site)
        // FIPS Node's tunnel carries the port; the engine's loopback door can't.
        let node = FipsNodeRouteLogic.ingressBase(meshNpub: real, boundNodes: [:], useDNS: false)!
        XCTAssertTrue(FipsURL.reachesPort(base: node, forViewer: viewer))
        XCTAssertEqual(FipsURL.ingressURL(base: node, forViewer: viewer)?.port, 4881)
        XCTAssertEqual(FipsURL.ingressURL(base: node, forViewer: viewer)?.path, "/fips")
        XCTAssertFalse(FipsURL.reachesPort(base: base, forViewer: viewer))
        XCTAssertNil(FipsURL.ingressURL(base: base, forViewer: viewer))
        // Still mesh-only: never the internet, never a non-npub .fips host.
        XCTAssertEqual(FipsURL.route(url("http://site.fips:4881/"), inApp: true), .refusedFips)
        XCTAssertEqual(FipsURL.route(url("http://example.com:4881/"), inApp: true), .web(url("http://example.com:4881/")))
        XCTAssertEqual(FipsURL.navigation(to: url("http://example.com:4881/"), isMainFrame: true, fromMesh: true),
                       .leaveMesh(url("http://example.com:4881/")))
        XCTAssertEqual(FipsURL.navigation(to: url("ws://\(real).fips:4881/"), isMainFrame: false, fromMesh: true), .refuse)
        XCTAssertNil(FipsURL.ingressURL(base: url("http://example.com:4881/"), forViewer: viewer))
    }

    /// A port other than 80 loads through the system network, as Safari
    /// does (Logen 2026-12-20): FIPS Node's tunnel carries it when it is on.
    func testOtherPortsLoadThroughTheSystemNetwork() {
        let real = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
        let viewer = url("nvfips://\(real):8080/a/b?c=1#top")
        XCTAssertEqual(FipsURL.systemURL(forViewer: viewer)?.absoluteString,
                       "http://\(real).fips:8080/a/b?c=1", "the site's own name and port, no fragment")
        XCTAssertEqual(FipsURL.systemURL(forViewer: url("nvfips://\(real):8080"))?.absoluteString,
                       "http://\(real).fips:8080/")
        XCTAssertNil(FipsURL.systemURL(forViewer: url("nvfips://\(real)/")), "port 80 stays on the app's own mesh")
        XCTAssertNil(FipsURL.systemURL(forViewer: url("nvfips://\(real):80/")))
        XCTAssertNil(FipsURL.systemURL(forViewer: url("nvfips://example.com:8080/")))
        XCTAssertNil(FipsURL.systemURL(forViewer: url("http://\(real).fips:8080/")), "viewer URLs only")
        // An fd00::/8 literal is an ordinary web load already: the system routes it.
        XCTAssertEqual(FipsURL.route(url("http://[fd12:3456::1]:8080/"), inApp: true), .web(url("http://[fd12:3456::1]:8080/")))
    }

    func testAMeshRouteIsAFipsAddressOnATunnel() {
        XCTAssertTrue(FipsURL.hasMeshRoute(interfaces: [("lo0", "::1"), ("utun7", "fd9b:1c2d:3e4f::1")]))
        XCTAssertFalse(FipsURL.hasMeshRoute(interfaces: [("en0", "fd2d:b864:a993::43a")]), "a router's LAN prefix is not the mesh")
        XCTAssertFalse(FipsURL.hasMeshRoute(interfaces: [("utun3", "fe80::1"), ("utun4", "2001:db8::1")]))
        XCTAssertFalse(FipsURL.hasMeshRoute(interfaces: [("utun5", "fd7a:115c:a1e0::1")]), "Tailscale is not the mesh")
        XCTAssertFalse(FipsURL.hasMeshRoute(interfaces: []))
        XCTAssertTrue(FipsURL.interfaceAddresses().contains { $0.name == "lo0" && $0.address == "::1" },
                      "reads the device's own interfaces")
    }

    func testTheDoorRequestKeepsTheTokenAndThePath() {
        let viewer = url("nvfips://\(npub)/css/site.css?v=2#x")
        XCTAssertEqual(FipsURL.ingressURL(base: base, forViewer: viewer)?.absoluteString,
                       "http://127.0.0.1:41234/abcdef0123456789/css/site.css?v=2")
        XCTAssertEqual(FipsURL.ingressURL(base: url("http://127.0.0.1:41234/abcdef0123456789/"), forViewer: url("nvfips://\(npub)"))?.absoluteString,
                       "http://127.0.0.1:41234/abcdef0123456789/")
        XCTAssertEqual(FipsURL.ingressURL(base: base, forViewer: url("nvfips://\(npub)/a%2Fb"))?.absoluteString,
                       "http://127.0.0.1:41234/abcdef0123456789/a%2Fb", "encoded path bytes pass through as they are")
        XCTAssertNil(FipsURL.ingressURL(base: url("http://example.com/t"), forViewer: viewer), "only a loopback door")
        XCTAssertNil(FipsURL.ingressURL(base: base, forViewer: url("http://\(npub).fips/")))
        XCTAssertEqual(FipsURL.hostHeader(forViewer: viewer), "\(npub).fips")
    }

    func testRedirectsStayOnTheMeshOrLeaveItOpenly() {
        let page = url("nvfips://\(npub)/old/page")
        XCTAssertEqual(FipsURL.redirectTarget("/new", from: page)?.absoluteString, "nvfips://\(npub)/new")
        XCTAssertEqual(FipsURL.redirectTarget("next", from: page)?.absoluteString, "nvfips://\(npub)/old/next")
        XCTAssertEqual(FipsURL.redirectTarget("http://\(npub).fips/x", from: page)?.absoluteString, "nvfips://\(npub)/x")
        XCTAssertEqual(FipsURL.redirectTarget("https://example.com/", from: page)?.absoluteString, "https://example.com/")
        XCTAssertNil(FipsURL.redirectTarget("http://site.fips/", from: page), "an unservable .fips target never reaches DNS")
        XCTAssertEqual(FipsURL.redirectTarget("http://\(npub).fips:8443/", from: page)?.absoluteString,
                       "nvfips://\(npub):8443/", "another port stays on the mesh")
    }

    func testASiteIsItsNpubAndItsPort() {
        let page = url("nvfips://\(npub):4881/a")
        XCTAssertTrue(FipsURL.sameSite(page, url("nvfips://\(npub):4881/b?c=1#d")))
        XCTAssertTrue(FipsURL.sameSite(url("nvfips://\(npub)/"), url("nvfips://\(npub):80/x")), "no port is port 80")
        XCTAssertFalse(FipsURL.sameSite(page, url("nvfips://\(npub):8080/a")))
        XCTAssertFalse(FipsURL.sameSite(page, url("nvfips://\(npub)/a")), "port 80 is another site too")
        XCTAssertFalse(FipsURL.sameSite(url("nvfips://\(npub)/a"), page))
        XCTAssertFalse(FipsURL.sameSite(page, url("https://example.com:4881/")))
        XCTAssertFalse(FipsURL.sameSite(url("https://example.com/"), url("https://example.com/")), "not a mesh page")
    }

    func testARedirectToAnotherPortIsAnotherSite() throws {
        for from in ["", ":4881"] {
            let page = url("nvfips://\(npub)\(from)/a.png")
            for to in ["/b.png", "b.png", "http://\(npub).fips\(from)/b.png", "nvfips://\(npub)\(from)/b.png"] {
                let next = try XCTUnwrap(FipsURL.redirectTarget(to, from: page))
                XCTAssertTrue(FipsURL.sameSite(next, page), "same port: \(to)")
            }
            for to in ["http://\(npub).fips:8080/b", "//\(npub):8080/b", "nvfips://\(npub):8080/b", "https://\(npub).fips:443/b"] {
                let next = try XCTUnwrap(FipsURL.redirectTarget(to, from: page))
                XCTAssertFalse(FipsURL.sameSite(next, page), "another port: \(to)")
            }
        }
        let next = try XCTUnwrap(FipsURL.redirectTarget("http://\(npub).fips/b", from: url("nvfips://\(npub):4881/a")))
        XCTAssertFalse(FipsURL.sameSite(next, url("nvfips://\(npub):4881/a")), "4881 to 80")
    }

    func testLinkTapsRouteByHost() {
        let site = url("http://\(npub).fips/")
        XCTAssertEqual(FipsURL.route(site, inApp: true), .mesh(url("nvfips://\(npub)/")))
        XCTAssertEqual(FipsURL.route(site, inApp: false), .mesh(url("nvfips://\(npub)/")),
                       "with the toggle off a .fips link still never goes to the system browser")
        XCTAssertEqual(FipsURL.route(url("http://site.fips/"), inApp: true), .refusedFips)
        XCTAssertEqual(FipsURL.route(url("http://site.fips/"), inApp: false), .refusedFips)
        XCTAssertEqual(FipsURL.route(url("https://example.com/a"), inApp: true), .web(url("https://example.com/a")))
        XCTAssertEqual(FipsURL.route(url("http://example.com/a"), inApp: true), .web(url("http://example.com/a")))
        XCTAssertEqual(FipsURL.route(url("https://example.com/a"), inApp: false), .system)
        XCTAssertEqual(FipsURL.route(url("mailto:a@example.com"), inApp: true), .system)
        XCTAssertEqual(FipsURL.route(url("lightning:lnbc1"), inApp: true), .system)
        XCTAssertEqual(FipsURL.route(url("nvfips://\(npub)/a"), inApp: false), .mesh(url("nvfips://\(npub)/a")))
        XCTAssertEqual(FipsURL.route(url("nvfips://example.com/"), inApp: true), .refusedFips)
    }

    func testNothingInsideThePageReachesAFipsHostOverTheNetwork() {
        let site = url("http://\(npub).fips/a")
        XCTAssertEqual(FipsURL.navigation(to: site, isMainFrame: true, fromMesh: false), .load(url("nvfips://\(npub)/a")))
        XCTAssertEqual(FipsURL.navigation(to: site, isMainFrame: false, fromMesh: false), .refuse, "a .fips frame is refused, not loaded")
        XCTAssertEqual(FipsURL.navigation(to: url("ws://\(npub).fips/"), isMainFrame: true, fromMesh: false), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("https://site.fips/"), isMainFrame: true, fromMesh: false), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("nvfips://\(npub)/x"), isMainFrame: false, fromMesh: false), .allow)
        XCTAssertEqual(FipsURL.navigation(to: url("nvfips://site/"), isMainFrame: true, fromMesh: false), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("https://example.com/"), isMainFrame: false, fromMesh: false), .allow)
        XCTAssertEqual(FipsURL.navigation(to: url("about:blank"), isMainFrame: true, fromMesh: false), .allow)
        XCTAssertEqual(FipsURL.navigation(to: url("data:text/html,hi"), isMainFrame: true, fromMesh: false), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("nostr:npub1abc"), isMainFrame: true, fromMesh: false), .external)
        XCTAssertEqual(FipsURL.navigation(to: url("lightning:lnbc1"), isMainFrame: true, fromMesh: false), .external)
    }

    func testAMeshPageReachesNoInternetHostByItself() {
        let web = url("https://owner.example/b")
        XCTAssertEqual(FipsURL.navigation(to: web, isMainFrame: true, fromMesh: true), .leaveMesh(web), "a page leave waits for the reader")
        let leave = url("nvleave:" + web.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        XCTAssertEqual(FipsURL.navigation(to: leave, isMainFrame: true, fromMesh: true), .leaveMesh(web), "a clicked link, handed over")
        XCTAssertEqual(FipsURL.navigation(to: leave, isMainFrame: false, fromMesh: true), .refuse)
        let fipsLeave = url("nvleave:" + "http://\(npub).fips/a".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        XCTAssertEqual(FipsURL.navigation(to: fipsLeave, isMainFrame: true, fromMesh: true), .load(url("nvfips://\(npub)/a")))
        XCTAssertEqual(FipsURL.navigation(to: url("nvleave:javascript%3Aalert(1)"), isMainFrame: true, fromMesh: true), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("nvleave:nostr%3Anpub1abc"), isMainFrame: true, fromMesh: true), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: web, isMainFrame: false, fromMesh: true), .refuse, "a frame off the mesh is refused")
        XCTAssertEqual(FipsURL.navigation(to: url("wss://owner.example/s"), isMainFrame: true, fromMesh: true), .refuse)
        XCTAssertEqual(FipsURL.navigation(to: url("nvfips://\(npub)/x"), isMainFrame: true, fromMesh: true), .allow)
        XCTAssertEqual(FipsURL.navigation(to: url("http://\(npub).fips/a"), isMainFrame: true, fromMesh: true),
                       .load(url("nvfips://\(npub)/a")))
        XCTAssertEqual(FipsURL.navigation(to: web, isMainFrame: true, fromMesh: false), .allow, "web to web is a browser")
    }

    private func matches(_ filters: [String], _ s: String) -> Bool {
        filters.contains { f in
            (try! NSRegularExpression(pattern: f, options: .caseInsensitive))
                .firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
    }

    func testTheBlockRulesCatchEveryFipsHostShape() {
        for scheme in ["http", "https", "ws", "wss"] {
            for host in ["\(npub).fips", "\(npub).fips.", "site.FIPS", "a.b.fips."] {
                for tail in ["/", "/x?y", ":80/", ":443/", ""] {
                    let s = "\(scheme)://\(host)\(tail)"
                    XCTAssertTrue(matches(FipsURL.fipsBlockFilters, s), "not blocked: \(s)")
                }
            }
            XCTAssertFalse(matches(FipsURL.fipsBlockFilters, "\(scheme)://fips.example.com/"))
            XCTAssertFalse(matches(FipsURL.fipsBlockFilters, "\(scheme)://example.com/a.fips"))
        }
        for s in ["https://owner.example/b", "http://1.2.3.4/", "ws://x/", "wss://x:443/"] {
            XCTAssertTrue(matches(FipsURL.offMeshFilters, s), "a mesh page would reach \(s)")
        }
        XCTAssertFalse(matches(FipsURL.offMeshFilters, "nvfips://\(npub)/"))
        XCTAssertFalse(matches(FipsURL.offMeshFilters, "data:text/html,hi"))
        XCTAssertTrue(matches([FipsURL.meshTopURL], "nvfips://\(npub)/"))
        XCTAssertFalse(matches([FipsURL.meshTopURL], "https://example.com/?nvfips:"))
    }

    func testTheOffMeshRulesHoldOnlyOnMeshPages() throws {
        let rules = try JSONSerialization.jsonObject(with: Data(FipsURL.browserRulesJSON.utf8)) as! [[String: Any]]
        let triggers = rules.map { $0["trigger"] as! [String: Any] }
        XCTAssertEqual(rules.count, FipsURL.fipsBlockFilters.count + FipsURL.offMeshFilters.count)
        XCTAssertTrue(rules.allSatisfy { ($0["action"] as? [String: String])?["type"] == "block" })
        for t in triggers where FipsURL.offMeshFilters.contains(t["url-filter"] as! String) {
            XCTAssertEqual(t["if-top-url"] as? [String], [FipsURL.meshTopURL])
        }
        for t in triggers where FipsURL.fipsBlockFilters.contains(t["url-filter"] as! String) {
            XCTAssertNil(t["if-top-url"], ".fips hosts are blocked on every page")
        }
    }

    func testTypedAddressesGetAScheme() {
        XCTAssertEqual(FipsURL.typedURL("\(npub).fips/a")?.absoluteString, "http://\(npub).fips/a")
        XCTAssertEqual(FipsURL.typedURL("  example.com  ")?.absoluteString, "https://example.com")
        XCTAssertEqual(FipsURL.typedURL("https://example.com/x")?.absoluteString, "https://example.com/x")
        XCTAssertEqual(FipsURL.typedURL("http://\(npub).fips/")?.absoluteString, "http://\(npub).fips/")
        XCTAssertNil(FipsURL.typedURL(""))
        XCTAssertNil(FipsURL.typedURL("two words"))
    }

    func testPageTextIsEscaped() {
        XCTAssertEqual(FipsURL.htmlEscaped(#"<a href="x">'&'</a>"#), "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;")
        XCTAssertEqual(FipsURL.htmlEscaped("plain"), "plain")
    }

    // X sends in-app browsers to `x-safari-https://…` (its open-in-Safari wrapper).
    func testXSafariWrapperUnwrapsToTheRealLink() {
        XCTAssertEqual(FipsURL.unwrapAppRedirect(url("x-safari-https://redirect.x.com/?ct=rw-null&rw_tt=thread"))?.absoluteString,
                       "https://redirect.x.com/?ct=rw-null&rw_tt=thread")
        XCTAssertEqual(FipsURL.unwrapAppRedirect(url("X-Safari-HTTPS://x.com/jack/status/20"))?.absoluteString,
                       "https://x.com/jack/status/20")
        XCTAssertEqual(FipsURL.unwrapAppRedirect(url("x-safari-http://example.com/a"))?.absoluteString, "http://example.com/a")
        let target = "https://x.com/jack/status/20?s=1"
        let wrapped = "x-safari-https://redirect.x.com/?url=" + target.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        XCTAssertEqual(FipsURL.unwrapAppRedirect(url(wrapped))?.absoluteString, target, "a url= target is the real link")
        XCTAssertNil(FipsURL.unwrapAppRedirect(url("x-safari-javascript:alert(1)")), "only http(s) comes out")
        XCTAssertEqual(FipsURL.unwrapAppRedirect(url("x-safari-https://redirect.x.com/?url=javascript%3Aalert(1)"))?.scheme, "https",
                       "a non-http url= target is ignored: the wrapper's own https link opens")
        XCTAssertNil(FipsURL.unwrapAppRedirect(url("https://x.com/jack")))
        XCTAssertNil(FipsURL.unwrapAppRedirect(url("twitter://user?screen_name=jack")))
        XCTAssertEqual(FipsURL.navigation(to: url("x-safari-https://x.com/a"), isMainFrame: true, fromMesh: false), .external,
                       "the wrapper itself is still another scheme: the browser unwraps it before asking")
    }
}

/// The engine's ingress codes as the browser reads them.
final class MeshSiteIngressTests: XCTestCase {
    func testNoTreeParentIsWaitingAndEverythingElseFailed() {
        XCTAssertEqual(MeshSiteIngress(failure: -10), .notReady)
        XCTAssertTrue(MeshSiteIngress(failure: -10).isWaiting)
        for rc: Int32 in [-1, -3, -5, -6, -9, -11] {
            XCTAssertEqual(MeshSiteIngress(failure: rc), .failed, "rc \(rc)")
        }
        XCTAssertFalse(MeshSiteIngress.failed.isWaiting)
        let base = URL(string: "http://127.0.0.1:1/t")!
        XCTAssertEqual(MeshSiteIngress.ready(base).url, base)
        XCTAssertNil(MeshSiteIngress.notReady.url)
    }

}

/// A1 (NV_XSS_CHECK_2026_12_10): what another app gets without asking.
final class FipsURLHandoffTests: XCTestCase {

    func testHandoffOpensOnlySafeSchemesDirectly() {
        for link in ["mailto:a@example.com", "tel:+15551234567", "nostr:npub1abc",
                     "https://example.com/x", "http://example.com", "MAILTO:A@B.C", "Nostr:note1x"] {
            XCTAssertEqual(FipsURL.handoff(for: URL(string: link)!), .direct, link)
        }
    }

    func testHandoffAsksForWalletSignerIntentAndUnknownSchemes() {
        for link in ["lightning:lnbc10n1pexample", "LIGHTNING:LNBC1", "bitcoin:bc1qexample?amount=1",
                     "nostr+walletconnect://abc?relay=wss://r.example&secret=s",
                     "nostrconnect://abc?relay=wss://r.example", "intent://pay#Intent;scheme=x;end",
                     "cashu:cashuAexample", "javascript:alert(1)",
                     "file:///etc/passwd", "data:text/html,hi", "someapp://do?x=1"] {
            XCTAssertEqual(FipsURL.handoff(for: URL(string: link)!), .ask, link)
        }
    }

    /// A pair or connect link in a note, DM or page never reaches FIPS Node
    /// or Meshign: they would take it as Nostr Vault's own (H5).
    func testHandoffRefusesFipsNodeAndMeshignLinks() {
        for link in ["fipsnode://pair?app=npub1x&name=Nostr%20Vault&n=00&return=nostrvault://fipsnode",
                     "FIPSNODE://pair?app=npub1x", "fipsnode:", "meshign://connect?client=ab&return=nostrvault://signer",
                     "MeshIgn://connect"] {
            XCTAssertEqual(FipsURL.handoff(for: URL(string: link)!), .refuse, link)
            XCTAssertEqual(FipsURL.route(URL(string: link)!, inApp: true), .system, "then handOff drops it: \(link)")
        }
    }

    /// Our own scheme either: a `nostrvault://signer?link=` in a note would
    /// answer a pending Meshign sign-in with someone else's signer.
    func testHandoffRefusesNostrVaultLinks() {
        for link in ["nostrvault://signer?link=bunker%3A%2F%2Fabc", "nostrvault:p/npub1", "NostrVault://fipsnode?node=npub1x", "nostrvault:"] {
            XCTAssertEqual(FipsURL.handoff(for: URL(string: link)!), .refuse, link)
        }
    }

    /// The browser hands back every non-web scheme; none of the dangerous
    /// ones may then go straight through.
    func testEveryExternalNavigationOfAWalletLinkAsks() {
        let wallet = URL(string: "lightning:lnbc10n1pexample")!
        XCTAssertEqual(FipsURL.navigation(to: wallet, isMainFrame: true, fromMesh: false), .external)
        XCTAssertEqual(FipsURL.route(wallet, inApp: true), .system)
        XCTAssertEqual(FipsURL.handoff(for: wallet), .ask)
    }
}
