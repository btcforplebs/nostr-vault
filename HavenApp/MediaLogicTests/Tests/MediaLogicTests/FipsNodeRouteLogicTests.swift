import XCTest
@testable import MediaLogic

/// The FIPS Node path (plan P4): addresses, bases, the switch and the hand back.
final class FipsNodeRouteLogicTests: XCTestCase {
    // The secp256k1 generator key and its fd address, pinned in fips-core's
    // identity tests and fips-apple docs/BRIDGE_CONTRACT.md.
    private let gNpub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    private let gAddr = "fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2"
    private let mac = "npub1zv3qmj7xz7znehyqwzpc26fcjxtcf7tpxeevxx93ymgm6kw7gjpqp9npvh"
    private let macNode = "npub1927ye6w57stma7yntatltdphes2fugdn8ktqdmp72225crrvgwqq4p7rkd"

    override func tearDown() {
        FipsNodePath.set(.engine)
        super.tearDown()
    }

    // MARK: Addresses and bases

    func testFipsAddressMatchesUpstreamVector() {
        XCTAssertEqual(FipsNodeRouteLogic.fipsAddress(npub: gNpub), gAddr)
        XCTAssertNil(FipsNodeRouteLogic.fipsAddress(npub: "npub1nope"))
        XCTAssertNil(FipsNodeRouteLogic.fipsAddress(npub: String(gNpub.dropLast()) + "x"), "bad checksum")
    }

    func testBoundDeviceIsReachedAtItsNodeOthersAtTheirMeshKey() {
        let bound = [mac: macNode]
        XCTAssertEqual(FipsNodeRouteLogic.target(meshNpub: mac, boundNodes: bound), macNode)
        XCTAssertEqual(FipsNodeRouteLogic.target(meshNpub: gNpub, boundNodes: bound), gNpub)
    }

    func testIngressBaseIOSUsesFipsDNSMacUsesFdLiteral() {
        let bound = [mac: macNode]
        XCTAssertEqual(FipsNodeRouteLogic.ingressBase(meshNpub: mac, boundNodes: bound, useDNS: true)?.absoluteString,
                       "http://\(macNode).fips")
        XCTAssertEqual(FipsNodeRouteLogic.ingressBase(meshNpub: gNpub, boundNodes: [:], useDNS: false)?.absoluteString,
                       "http://[\(gAddr)]")
        XCTAssertNil(FipsNodeRouteLogic.ingressBase(meshNpub: "not-an-npub", boundNodes: [:], useDNS: true))
    }

    func testOnlyBasesWeMakePassAsFipsNodeBases() {
        let ok = ["http://\(gNpub).fips", "http://[\(gAddr)]", "http://[\(gAddr)]/"]
        for s in ok { XCTAssertTrue(FipsNodeRouteLogic.isFipsNodeBase(URL(string: s)!), s) }
        let bad = [
            "https://\(gNpub).fips",               // not plain HTTP
            "http://\(gNpub).fips:8080",           // a port
            "http://\(gNpub).fips/token",          // a path
            "http://evil.fips",                    // not an npub
            "http://[fd7a:115c:a1e0::1]",          // Tailscale, not FIPS
            "http://[fe80::1]",                    // not fd
            "http://example.com",
            "http://user@\(gNpub).fips",
        ]
        for s in bad { XCTAssertFalse(FipsNodeRouteLogic.isFipsNodeBase(URL(string: s)!), s) }
    }

    func testViewerAcceptsFipsNodeBase() {
        let viewer = URL(string: "nvfips://\(gNpub)/blog/post?x=1")!
        XCTAssertNotNil(FipsURL.npub(inViewer: viewer))
        let door = FipsURL.ingressURL(base: URL(string: "http://\(gNpub).fips")!, forViewer: viewer)
        XCTAssertEqual(door?.absoluteString, "http://\(gNpub).fips/blog/post?x=1")
        XCTAssertNil(FipsURL.ingressURL(base: URL(string: "http://example.com")!, forViewer: viewer))
    }

    // MARK: Switch logic

    func testSwitchSteps() {
        let up = FipsNodeState.running(npub: gNpub, address: gAddr)
        let moved = FipsNodeState.running(npub: gNpub, address: "fd00::2")
        typealias L = FipsNodeSwitchLogic
        XCTAssertEqual(L.step(route: .engine, probe: up, busy: false), .handOver(address: gAddr))
        XCTAssertEqual(L.step(route: .engine, probe: up, busy: true), .waitForIdle)
        XCTAssertEqual(L.step(route: .engine, probe: .absent, busy: false), .none)
        XCTAssertEqual(L.step(route: .engine, probe: .installedIdle, busy: false), .none)
        XCTAssertEqual(L.step(route: .fipsNode(address: gAddr), probe: up, busy: false), .none)
        XCTAssertEqual(L.step(route: .fipsNode(address: gAddr), probe: moved, busy: false), .readdress(address: "fd00::2"))
        XCTAssertEqual(L.step(route: .fipsNode(address: gAddr), probe: moved, busy: true), .waitForIdle)
        // Hand back never waits for a copy: the engine is the only path left.
        XCTAssertEqual(L.step(route: .fipsNode(address: gAddr), probe: .absent, busy: true), .handBack)
        XCTAssertEqual(L.step(route: .fipsNode(address: gAddr), probe: .installedIdle, busy: false), .handBack)
    }

    // MARK: Switcher: the effects, in order

    private final class Recorder: FipsNodeSwitchEffects {
        var isBusy = false
        var mesh = true
        var calls: [String] = []
        /// FipsNodePath as each effect saw it.
        var pathAtStop: FipsNodeRoute?
        func busy() -> Bool { isBusy }
        func meshOn() -> Bool { mesh }
        func stopEngine() { calls.append("stopEngine"); pathAtStop = FipsNodePath.current }
        func resumeEngine() { calls.append("resumeEngine") }
        func listenFd(address: String?) { calls.append("listenFd(\(address ?? "off"))") }
        func restartRelay() { calls.append("restartRelay") }
        var mark: String?
        var macSync = false
        func macSyncBusy() -> Bool { macSync }
        func copyMark() -> String? { mark }
        func cancelCopy() { calls.append("cancelCopy") }
    }

    /// A clock the test moves by hand.
    private final class Clock {
        var t = Date(timeIntervalSince1970: 1_000)
        func advance(_ s: TimeInterval) { t = t.addingTimeInterval(s) }
    }

    func testStuckCopyIsCancelledAfter60sThenSwitches() {
        let fx = Recorder()
        fx.isBusy = true
        fx.mark = "fetching notes 100 3"
        let clock = Clock()
        let sw = FipsNodeSwitcher(effects: fx, now: { clock.t })
        XCTAssertEqual(sw.settled(.running(npub: gNpub, address: gAddr)), .waitForIdle)
        clock.advance(55)
        XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle, "under 60 s: still waits")
        XCTAssertEqual(fx.calls, [])
        clock.advance(5)
        XCTAssertEqual(sw.retryIfWaiting(), .handOver(address: gAddr))
        XCTAssertEqual(fx.calls, ["cancelCopy", "stopEngine", "listenFd(\(gAddr))", "restartRelay"])
        XCTAssertNil(sw.waiting)
    }

    func testMovingCopyIsNeverCancelled() {
        let fx = Recorder()
        fx.isBusy = true
        let clock = Clock()
        let sw = FipsNodeSwitcher(effects: fx, now: { clock.t })
        fx.mark = "fetching notes 100 3"
        sw.settled(.running(npub: gNpub, address: gAddr))
        for i in 1...10 {
            clock.advance(30)
            fx.mark = "fetching notes \(100 + i) 3"
            XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle)
        }
        XCTAssertEqual(fx.calls, [], "5 min of progress: no cancel, no switch")
    }

    func testMacSyncStillHoldsAfterAStuckCopyIsCancelled() {
        let fx = Recorder()
        fx.isBusy = true
        fx.macSync = true
        fx.mark = "fetching notes 100 3"
        let clock = Clock()
        let sw = FipsNodeSwitcher(effects: fx, now: { clock.t })
        sw.settled(.running(npub: gNpub, address: gAddr))
        clock.advance(60)
        XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle, "the Mac sync holds the switch")
        XCTAssertEqual(fx.calls, ["cancelCopy"])
        clock.advance(5)
        XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle)
        XCTAssertEqual(fx.calls, ["cancelCopy"], "no cancel on every retry")
        fx.mark = nil
        fx.macSync = false
        fx.isBusy = false
        XCTAssertEqual(sw.retryIfWaiting(), .handOver(address: gAddr))
    }

    func testMacSyncAloneHasNoDeadline() {
        let fx = Recorder()
        fx.isBusy = true
        fx.mark = nil // the Mac's full-history sync, no mesh copy
        let clock = Clock()
        let sw = FipsNodeSwitcher(effects: fx, now: { clock.t })
        sw.settled(.running(npub: gNpub, address: gAddr))
        clock.advance(600)
        XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle)
        XCTAssertEqual(fx.calls, [])
    }

    func testNewWaitStartsItsOwnClock() {
        let fx = Recorder()
        fx.isBusy = true
        fx.mark = "starting"
        let clock = Clock()
        let sw = FipsNodeSwitcher(effects: fx, now: { clock.t })
        sw.settled(.running(npub: gNpub, address: gAddr))
        clock.advance(50)
        sw.settled(.absent) // FIPS Node went away: the wait ends
        clock.advance(50)
        XCTAssertEqual(sw.settled(.running(npub: gNpub, address: gAddr)), .waitForIdle,
                       "an old wait's time does not count")
        XCTAssertEqual(fx.calls, [])
    }

    func testHandOverStopsEngineOpensFdAndRestartsRelay() {
        let fx = Recorder()
        let sw = FipsNodeSwitcher(effects: fx)
        XCTAssertEqual(sw.settled(.running(npub: gNpub, address: gAddr)), .handOver(address: gAddr))
        XCTAssertEqual(fx.calls, ["stopEngine", "listenFd(\(gAddr))", "restartRelay"])
        XCTAssertEqual(FipsNodePath.current, .fipsNode(address: gAddr))
        // The path is set before the engine stops, so nothing restarts it.
        XCTAssertEqual(fx.pathAtStop, .fipsNode(address: gAddr))
        XCTAssertTrue(FipsNodePath.isActive)
    }

    func testHandBackClosesFdResumesEngineAndRestartsRelay() {
        let fx = Recorder()
        let sw = FipsNodeSwitcher(effects: fx)
        sw.settled(.running(npub: gNpub, address: gAddr))
        fx.calls = []
        fx.isBusy = true // a copy in flight does not hold the hand back
        XCTAssertEqual(sw.settled(.absent), .handBack)
        XCTAssertEqual(fx.calls, ["listenFd(off)", "resumeEngine", "restartRelay"])
        XCTAssertEqual(FipsNodePath.current, .engine)
        XCTAssertFalse(FipsNodePath.isActive)
    }

    func testSwitchWaitsForCopyThenGoes() {
        let fx = Recorder()
        fx.isBusy = true
        let sw = FipsNodeSwitcher(effects: fx)
        let up = FipsNodeState.running(npub: gNpub, address: gAddr)
        XCTAssertEqual(sw.settled(up), .waitForIdle)
        XCTAssertEqual(fx.calls, [])
        XCTAssertEqual(FipsNodePath.current, .engine, "no move mid-copy")
        XCTAssertEqual(sw.retryIfWaiting(), .waitForIdle)
        fx.isBusy = false
        XCTAssertEqual(sw.retryIfWaiting(), .handOver(address: gAddr))
        XCTAssertEqual(fx.calls, ["stopEngine", "listenFd(\(gAddr))", "restartRelay"])
        XCTAssertNil(sw.retryIfWaiting(), "nothing left waiting")
    }

    func testFipsNodeStoppingWhileWaitingCancelsTheSwitch() {
        let fx = Recorder()
        fx.isBusy = true
        let sw = FipsNodeSwitcher(effects: fx)
        sw.settled(.running(npub: gNpub, address: gAddr))
        XCTAssertEqual(sw.settled(.absent), .none)
        XCTAssertNil(sw.waiting)
        fx.isBusy = false
        XCTAssertNil(sw.retryIfWaiting())
        XCTAssertEqual(fx.calls, [])
    }

    func testMeshOffKeepsFdClosedAndClosesAnOpenOne() {
        let fx = Recorder()
        fx.mesh = false
        let sw = FipsNodeSwitcher(effects: fx)
        // Off before FIPS Node comes: the hand over still moves the path,
        // but the fd listener does not open.
        sw.settled(.running(npub: gNpub, address: gAddr))
        XCTAssertEqual(fx.calls, ["stopEngine", "listenFd(off)", "restartRelay"])
        // Already open, then turned off: it closes.
        let fx2 = Recorder()
        let sw2 = FipsNodeSwitcher(effects: fx2)
        sw2.settled(.running(npub: gNpub, address: gAddr))
        fx2.calls = []
        fx2.mesh = false
        sw2.meshSwitchChanged()
        XCTAssertEqual(fx2.calls, ["listenFd(off)"])
    }

    func testMeshOnAgainReopensFdWhileFipsNodeRuns() {
        let fx = Recorder()
        fx.mesh = false
        let sw = FipsNodeSwitcher(effects: fx)
        sw.settled(.running(npub: gNpub, address: gAddr))
        fx.calls = []
        fx.mesh = true
        sw.meshSwitchChanged()
        XCTAssertEqual(fx.calls, ["listenFd(\(gAddr))"])
        // On the engine path the switch has nothing to open.
        sw.settled(.absent)
        fx.calls = []
        sw.meshSwitchChanged()
        XCTAssertEqual(fx.calls, [])
    }

    func testReaddressMovesFdListenerOnly() {
        let fx = Recorder()
        let sw = FipsNodeSwitcher(effects: fx)
        sw.settled(.running(npub: gNpub, address: gAddr))
        fx.calls = []
        XCTAssertEqual(sw.settled(.running(npub: gNpub, address: "fd00::2")), .readdress(address: "fd00::2"))
        XCTAssertEqual(fx.calls, ["listenFd(fd00::2)", "restartRelay"])
        XCTAssertEqual(FipsNodePath.current, .fipsNode(address: "fd00::2"))
    }

    // MARK: Browser-relay push frames

    func testRelayPushFramesAndResult() {
        let ev1 = #"{"id":"aa","pubkey":"p","kind":1,"created_at":1,"tags":[],"content":"hi","sig":"s"}"#
        let ev2 = #"{"id":"bb","pubkey":"p","kind":1,"created_at":2,"tags":[],"content":"yo","sig":"s"}"#
        let frames = FipsNodeRelayPush.frames(eventsJSON: "[\(ev1),\(ev2)]")
        XCTAssertEqual(frames?.map(\.id), ["aa", "bb"])
        XCTAssertTrue(frames?[0].frame.hasPrefix(#"["EVENT",{"#) == true)
        XCTAssertEqual(FipsNodeRelayPush.frames(eventsJSON: ev1)?.map(\.id), ["aa"])
        XCTAssertNil(FipsNodeRelayPush.frames(eventsJSON: "[]"))
        XCTAssertNil(FipsNodeRelayPush.frames(eventsJSON: #"[{"kind":1}]"#))

        XCTAssertNil(FipsNodeRelayPush.ack(#"["NOTICE","x"]"#))
        let ok = FipsNodeRelayPush.ack(#"["OK","aa",true,""]"#)
        XCTAssertEqual(ok?.id, "aa")
        let no = FipsNodeRelayPush.ack(#"["OK","bb",false,"restricted: owner only"]"#)!

        let json = FipsNodeRelayPush.result(ids: ["aa", "bb"], acks: [ok!, no], error: nil)
        let o = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        XCTAssertEqual(o["ok"] as? Bool, false)
        XCTAssertEqual(o["not_accepted"] as? [String], ["bb"])
        XCTAssertEqual((o["acks"] as? [[String: Any]])?.count, 2)

        let all = FipsNodeRelayPush.result(ids: ["aa"], acks: [ok!], error: nil)
        XCTAssertTrue(all.contains(#""ok":true"#))
        XCTAssertEqual(FipsNodeRelayPush.pageURL(pageNpub: gNpub, useDNS: true)?.absoluteString, "ws://\(gNpub).fips/")
    }
}

/// The probe believes a bridge "running" only with its address on a local
/// utun (Tron, #3501 should-fix: the bridge is unauthenticated loopback UDP).
final class FipsNodeProbeCheckTests: XCTestCase {
    private let addr = "fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2"
    private let npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"

    func testRunningNeedsItsAddressOnALocalTunnel() {
        let running = FipsNodeState.running(npub: npub, address: addr)
        let onUtun = [("en0", "fe80::1%en0"), ("utun4", "fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2")]
        XCTAssertEqual(FipsNodeProbeLogic.checked(running, interfaces: onUtun), running)
        // Same bytes spelled differently, with a zone.
        let spelled = [("utun2", "FD13:2F39:A98C:31BA:ADDB:A652:5F5D:43F2%utun2")]
        XCTAssertEqual(FipsNodeProbeLogic.checked(running, interfaces: spelled), running)
        // A fake bridge answer: no such tunnel, or the address on a non-tunnel.
        XCTAssertEqual(FipsNodeProbeLogic.checked(running, interfaces: [("utun4", "fd00::9")]), .absent)
        XCTAssertEqual(FipsNodeProbeLogic.checked(running, interfaces: [("en0", addr)]), .absent)
        XCTAssertEqual(FipsNodeProbeLogic.checked(running, interfaces: []), .absent)
        // Other answers pass as they are.
        XCTAssertEqual(FipsNodeProbeLogic.checked(.installedIdle, interfaces: []), .installedIdle)
    }
}
