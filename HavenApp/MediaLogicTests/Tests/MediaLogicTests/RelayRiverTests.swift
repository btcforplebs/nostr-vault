import CoreGraphics
import XCTest
@testable import MediaLogic

/// The relay river: what it shows, where it sits and how it is looked at.
final class RelayRiverTests: XCTestCase {
    private func map(_ lists: RiverMap.Lists, follows: [String] = [], posts: [String: [String]] = [:],
                     reads: [String: [String]] = [:], groups: Int = 0, devices: Int = 1) -> RiverMap {
        let ends = RiverMap.ends(lists, follows: follows, posts: posts, reads: reads)
        return RiverMap(sources: ends.sources, outlets: ends.outlets,
                        groups: (0..<groups).map { .init(id: "g\($0)", name: "Group \($0)", relay: "groups.example.com", members: nil) },
                        devices: (0..<devices).map { .init(id: "d\($0)", name: "D\($0)", icon: "iphone", status: "", inReach: true) },
                        relaysKnown: ends.known)
    }

    // MARK: Real data only

    func testNothingKnownDrawsNothing() {
        let empty = map(.init())
        XCTAssertTrue(empty.sources.isEmpty)
        XCTAssertTrue(empty.outlets.isEmpty)
        let layout = RiverLayout(empty, width: 402)
        XCTAssertTrue(layout.inflow.isEmpty)
        XCTAssertTrue(layout.outflow.isEmpty)
    }

    /// Follows' lists arrive over seconds and change the order.
    func testARelayKeepsItsSeatAsMoreComeIn() {
        let few = map(.init(read: ["wss://a.example.com", "wss://b.example.com"]))
        let before = RiverLayout(few, width: 402)
        let seats = Dictionary(uniqueKeysWithValues: zip(few.sources.map(\.id), before.sources))
        let posts = Dictionary(uniqueKeysWithValues: (0..<40).map { ("p\($0)", ["wss://b.example.com", "wss://r\($0 % 20).example.com"]) })
        let many = map(.init(read: ["wss://a.example.com", "wss://b.example.com", "wss://r3.example.com"]),
                       follows: posts.keys.sorted(), posts: posts)
        let after = RiverLayout(many, width: 402, seats: seats)
        XCTAssertEqual(after.sources.count, 22)
        for (i, source) in many.sources.enumerated() where seats[source.id] != nil {
            XCTAssertEqual(after.sources[i], seats[source.id])
        }
    }

    /// The first frame is drawn before the first read: a spot with nothing
    /// behind it stopped the app.
    func testEverySpotHasSomethingBehindIt() {
        XCTAssertTrue(RiverLayout(RiverMap(), width: 402).devices.isEmpty)
        for (groups, devices) in [(0, 1), (3, 2), (60, 9)] {
            let m = map(.init(read: ["wss://a.example.com"], write: ["wss://b.example.com"]), groups: groups, devices: devices)
            let layout = RiverLayout(m, width: 402)
            XCTAssertLessThanOrEqual(layout.devices.count, m.devices.count)
            XCTAssertLessThanOrEqual(layout.groups.count, m.groups.count)
            XCTAssertEqual(layout.sources.count, m.sources.count)
            XCTAssertEqual(layout.outlets.count, m.outlets.count)
        }
    }

    func testARelayAtBothEndsIsOneRelayInTwoPlaces() {
        let m = map(.init(read: ["wss://A.example.com/"], write: ["wss://a.example.com", "wss://b.example.com"]))
        XCTAssertEqual(m.sources.map(\.id), ["wss://a.example.com"])
        XCTAssertTrue(m.sources[0].postsHere)
        XCTAssertEqual(m.outlets.map(\.readsHere), [true, false])
    }

    func testFollowsRelaysCountEachPersonOnceAndOnlyReadOnesFlow() {
        let posts = ["p1": ["wss://a.example.com", "wss://a.example.com/"], "p2": ["wss://a.example.com", "wss://far.example.com"],
                     "stranger": ["wss://a.example.com"]]
        let m = map(.init(read: ["wss://a.example.com"]), follows: ["p1", "p2", "p2"], posts: posts)
        XCTAssertEqual(m.sources.map(\.id), ["wss://a.example.com", "wss://far.example.com"])
        XCTAssertEqual(m.sources[0].people, ["p1", "p2"])
        XCTAssertEqual(m.sources.map(\.flows), [true, false])
        XCTAssertTrue(RiverLayout(m, width: 402).inflow.allSatisfy { $0.relay == 0 })
    }

    func testOwnVaultsThisDeviceAndBlockedRelaysAreNotOnTheRiver() {
        let m = map(.init(read: ["ws://127.0.0.1:3355", "wss://vault.example.com", "wss://bad.example.com", "wss://ok.example.com"],
                          write: ["wss://vault.example.com?pulled=1", "wss://ok.example.com"],
                          blocked: ["wss://bad.example.com"], own: ["wss://vault.example.com"]),
                    follows: ["p"], posts: ["p": ["wss://bad.example.com", "ws://192.168.1.4", "wss://x.onion"]])
        XCTAssertEqual(m.sources.map(\.id), ["wss://ok.example.com"])
        XCTAssertEqual(m.outlets.map(\.id), ["wss://ok.example.com"])
    }

    func testEveryReadRelayIsDrawnPastTheCap() {
        let read = (0..<200).map { "wss://r\($0).example.com" }
        let far = (0..<50).map { "wss://f\($0).example.com" }
        let m = map(.init(read: read), follows: ["p"], posts: ["p": far])
        XCTAssertEqual(m.sources.count, 200)
        XCTAssertEqual(m.relaysKnown, 250)
    }

    func testWords() {
        let m = map(.init(read: ["wss://a.example.com"], write: ["wss://a.example.com"], messages: ["wss://dm.example.com"]),
                    follows: ["p"], posts: ["p": ["wss://a.example.com", "wss://far.example.com"]], reads: ["p": ["wss://a.example.com"]])
        func line(_ id: String) -> String { RiverMap.line(m.sources.first { $0.id == id }!) }
        XCTAssertEqual(line("wss://a.example.com"), "1 person you follow posts here. You post here too")
        XCTAssertEqual(line("wss://dm.example.com"), "Your messages arrive here")
        XCTAssertEqual(line("wss://far.example.com"), "1 person you follow posts here. Not read right now")
        XCTAssertEqual(RiverMap.line(m.outlets[0]), "You read and post here. 1 person you follow reads here")
        XCTAssertEqual(RiverMap.line(RiverMap.Group(id: "g", name: "G", relay: "r.example.com", members: nil)), "Lives on r.example.com")
    }

    // MARK: Layout

    private var busy: RiverMap {
        let people = (0..<300).map { "person\($0)" }
        let relays = (0..<40).map { "wss://r\($0).example.com" }
        var posts: [String: [String]] = [:]
        for (i, p) in people.enumerated() { posts[p] = [relays[i % 7], relays[i % 40]] }
        return map(.init(read: Array(relays.prefix(24)), write: Array(relays.prefix(9))), follows: people, posts: posts,
                   reads: posts, groups: 11, devices: 5)
    }

    func testTheSameRelaySitsInTheSameSpotEveryTime() {
        let a = RiverLayout(busy, width: 402), b = RiverLayout(busy, width: 402)
        XCTAssertEqual(a.sources, b.sources)
        XCTAssertEqual(a.inflow.map(\.people), b.inflow.map(\.people))
        // Not Swift's own hash, which changes every launch.
        var seeded = RiverLayout.Seeded("wss://a.example.com")
        XCTAssertEqual(seeded.next(in: 0...1), RiverLayoutTestsKnown.first, accuracy: 0.000001)
    }

    func testStreamsRunFromTheirRelayIntoThisDeviceAndOutToTheirOutlet() {
        for width: CGFloat in [402, 655, 1400] {
            let layout = RiverLayout(busy, width: width)
            for s in layout.inflow {
                XCTAssertEqual(s.points[0], layout.sources[s.relay])
                XCTAssertLessThan(RiverLayout.distance(s.points.last!, layout.core), RiverLayout.coreRadius)
                XCTAssertEqual(s.loose.first, 0)
                XCTAssertEqual(s.loose.last, 0)
            }
            for s in layout.outflow {
                XCTAssertLessThan(RiverLayout.distance(s.points[0], layout.core), RiverLayout.coreRadius)
                let gap = s.points.map { RiverLayout.distance($0, layout.outlets[s.relay]) }.min()!
                XCTAssertLessThan(gap, 4)
            }
            for strand in layout.inflow + layout.outflow {
                XCTAssertTrue(strand.people.allSatisfy { $0 >= 0 && $0 <= strand.length })
            }
        }
    }

    func testAReaderOfYourPostsSitsPastTheRelayNotBeforeIt() {
        let layout = RiverLayout(busy, width: 402)
        for s in layout.outflow {
            for d in s.people { XCTAssertGreaterThanOrEqual(s.spot(at: d).point.y, layout.outlets[s.relay].y - 1) }
        }
    }

    func testGroupsFillBothSidesWithoutTouchingEachOtherOrTheDevices() {
        for width: CGFloat in [402, 655, 1400] {
            for count in [1, 2, 3, 5, 8, 13, 24, 48, 60] {
                let layout = RiverLayout(map(.init(), groups: count, devices: 7), width: width)
                XCTAssertEqual(layout.groups.count, min(count, 48))
                let left = layout.groups.filter { $0.center.x < layout.core.x }.count
                XCTAssertEqual(left, (layout.groups.count + 1) / 2)
                for (i, a) in layout.groups.enumerated() {
                    XCTAssertGreaterThanOrEqual(a.center.x - a.radius, 0)
                    XCTAssertLessThanOrEqual(a.center.x + a.radius, width)
                    for b in layout.groups.dropFirst(i + 1) {
                        XCTAssertGreaterThan(RiverLayout.distance(a.center, b.center), a.radius + b.radius)
                    }
                    for d in layout.devices {
                        XCTAssertGreaterThan(RiverLayout.distance(a.center, d), a.radius + RiverLayout.deviceRadius)
                    }
                }
            }
        }
    }

    func testAnIPadOrMacUsesItsWidth() {
        XCTAssertEqual(RiverLayout.worldWidth(for: CGSize(width: 402, height: 874)), 402, accuracy: 0.01)
        XCTAssertEqual(RiverLayout.worldWidth(for: CGSize(width: 1400, height: 874)), 1400, accuracy: 0.01)
        XCTAssertEqual(RiverLayout.worldWidth(for: .zero), 402)
        let wide = RiverLayout(busy, width: 1400).sources
        XCTAssertLessThan(wide.map(\.x).min()!, 200)
        XCTAssertGreaterThan(wide.map(\.x).max()!, 1200)
    }

    // MARK: Camera

    private let phone = CGSize(width: 402, height: 874)

    func testPinchKeepsThePointUnderTheFingers() {
        var camera = RiverCamera()
        let finger = CGPoint(x: 120, y: 400), held = camera.world(finger, in: phone)
        camera.pinch(to: 3, holding: held, at: finger, in: phone, width: 402)
        let after = camera.screen(held, in: phone)
        XCTAssertEqual(after.x, finger.x, accuracy: 0.01)
        XCTAssertEqual(after.y, finger.y, accuracy: 0.01)
        camera.pinch(to: 500, holding: held, at: finger, in: phone, width: 402)
        XCTAssertEqual(camera.zoom, RiverCamera.zoomRange.upperBound)
    }

    func testAFlightLandsAndThenHoldsStill() {
        var camera = RiverCamera()
        camera.fly(to: CGPoint(x: 80, y: 437), zoom: 3)
        var steps = 0
        while camera.flying, steps < 600 { camera.step(dt: 1 / 60); steps += 1 }
        XCTAssertLessThan(steps, 180)
        XCTAssertEqual(camera.center, CGPoint(x: 80, y: 437))
        XCTAssertEqual(camera.zoom, 3)
        camera.fly(to: CGPoint(x: 201, y: 437), zoom: 1, animated: false)
        XCTAssertFalse(camera.flying)
        XCTAssertEqual(camera.zoom, 1)
    }
}

/// `Seeded("wss://a.example.com")`'s first number, fixed for good: a change
/// here moves every relay on everyone's river.
private enum RiverLayoutTestsKnown {
    static let first: CGFloat = 0.542852520942688
}
