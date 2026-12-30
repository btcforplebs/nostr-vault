import CoreGraphics
import XCTest
@testable import MediaLogic

/// The relay river: what it shows, where it sits and how it is looked at.
final class RelayRiverTests: XCTestCase {
    private func map(_ lists: RiverMap.Lists, follows: [String] = [], posts: [String: [String]] = [:],
                     reads: [String: [String]] = [:], groups: Int = 0, devices: Int = 1) -> RiverMap {
        let ends = RiverMap.ends(lists, follows: follows, posts: posts, reads: reads)
        return RiverMap(sources: ends.sources, outlets: ends.outlets,
                        groupRelays: (0..<groups).map { .init(id: "g\($0)", name: "Relay \($0)", host: "groups.example.com", groups: [], people: []) },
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
            XCTAssertLessThanOrEqual(layout.groups.count, m.groupRelays.count)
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
        XCTAssertEqual(line("wss://far.example.com"), "1 person you follow posts here")
        XCTAssertEqual(RiverMap.line(m.outlets[0]), "You read and post here. 1 person you follow reads here")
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

    /// Tod saw "nostr.wine" on the dot of the relay above it.
    func testNoIncomingNameTouchesAnyDotOnAPhone() {
        let real = ["relay.damus.io", "relay.primal.net", "nostr.wine", "nos.lol", "relay.ditto.pub", "relay.snort.social", "offchain.pub"]
        let page = CGRect(x: 0, y: 122, width: 402, height: 752)
        for round in 0..<60 {
            let hosts = round == 0 ? real : real.map { "\($0.prefix(9))\(round).example.com" }
            // Forty more relays that nothing is read from stand around them.
            let people = (0..<300).map { "p\($0)" }
            let posts = Dictionary(uniqueKeysWithValues: people.enumerated().map { i, p in (p, ["wss://\(hosts[i % 7])", "wss://far\(round)x\(i % 40).example.com"]) })
            let m = map(.init(read: hosts.map { "wss://\($0)" }), follows: people, posts: posts)
            // Every other time all of them already stood there, not streaming yet.
            let early = map(.init(), follows: people, posts: posts)
            let seats = round % 2 == 0 ? [:] : Dictionary(uniqueKeysWithValues: zip(early.sources.map(\.id), RiverLayout(early, width: 402).sources))
            let layout = RiverLayout(m, width: 402, seats: seats)
            let dots = zip(layout.sources, m.sources).map { (center: $0, radius: RiverLayout.dotRadius($1)) }
            XCTAssertEqual(m.sources.filter(\.flows).count, 7)
            XCTAssertEqual(dots.count, 47)
            var plates: [CGRect] = []
            for (i, source) in m.sources.enumerated() where source.flows {
                guard let plate = RiverLayout.namePlate(RiverLayout.nameSize(source.name), at: dots[i].center, radius: dots[i].radius,
                                                        dots: dots, names: plates, in: page) else { continue }
                XCTAssertTrue(page.contains(plate))
                for dot in dots {
                    let near = CGPoint(x: min(max(dot.center.x, plate.minX), plate.maxX), y: min(max(dot.center.y, plate.minY), plate.maxY))
                    XCTAssertGreaterThanOrEqual(RiverLayout.distance(near, dot.center), dot.radius, "round \(round): \(source.name)")
                }
                XCTAssertFalse(plates.contains { $0.intersects(plate) })
                plates.append(plate)
            }
            // Hiding a name is the last resort. Relays that keep an old spot have less room.
            XCTAssertGreaterThanOrEqual(plates.count, round == 0 ? 7 : round % 2 == 0 ? 6 : 5, "round \(round)")
        }
    }

    func testStreamsRunStraightInAtTheTopAndStraightOutAtTheBottom() {
        for width: CGFloat in [402, 655, 1400] {
            let layout = RiverLayout(busy, width: width), core = layout.core
            // The flat edge is as wide as the streams need.
            let corners = RiverLayout.corners(core, RiverLayout.shapeRadius)
            XCTAssertEqual(corners.count, 10)
            XCTAssertGreaterThan(corners.map(\.y).max()! - core.y, 54)
            XCTAssertGreaterThan(RiverLayout.shapeRadius * sin(.pi / 10), RiverLayout.edge)
            for s in layout.inflow {
                XCTAssertEqual(s.points[0], layout.sources[s.relay])
                let end = s.points.suffix(2)
                XCTAssertEqual(end.first!.x, end.last!.x)
                XCTAssertLessThanOrEqual(abs(end.last!.x - core.x), RiverLayout.edge + 0.01)
                XCTAssertEqual(end.last!.y, core.y - 54)
                XCTAssertEqual(s.loose.first, 0)
                XCTAssertEqual(s.loose.last, 0)
            }
            for s in layout.outflow {
                XCTAssertEqual(s.points[0].x, s.points[1].x)
                XCTAssertLessThanOrEqual(abs(s.points[0].x - core.x), RiverLayout.edge + 0.01)
                XCTAssertEqual(s.points[0].y, core.y + 54)
                let gap = s.points.map { RiverLayout.distance($0, layout.outlets[s.relay]) }.min()!
                XCTAssertLessThan(gap, 4)
            }
            for strand in layout.inflow + layout.outflow {
                XCTAssertTrue(strand.people.allSatisfy { $0 >= 0 && $0 <= strand.length })
            }
        }
    }

    /// Read from, messages arrive, both: each gets its own lines, and a relay that does both gets both.
    func testARelayGetsALineForEachThingThatArrives() {
        let people = (0..<30).map { "p\($0)" }, all = ["read", "messages", "both"].map { "wss://\($0).example.com" }
        let m = map(.init(read: [all[0], all[2]], messages: [all[1], all[2]]), follows: people,
                    posts: Dictionary(uniqueKeysWithValues: people.map { ($0, all) }))
        for width: CGFloat in [402, 1400] {
            let layout = RiverLayout(m, width: width)
            func lines(_ id: String, _ messages: Bool) -> [RiverLayout.Strand] {
                layout.inflow.filter { m.sources[$0.relay].id == id && $0.messages == messages }
            }
            XCTAssertEqual(all.map { lines($0, false).count }, [4, 0, 4])
            XCTAssertEqual(all.map { lines($0, true).count }, [0, RiverLayout.messageLines, RiverLayout.messageLines])
            // Whoever posts there is on the lines that are read, never on a message line.
            XCTAssertTrue(layout.inflow.filter(\.messages).allSatisfy { $0.people.isEmpty })
            XCTAssertEqual(lines(all[2], false).reduce(0) { $0 + $1.people.count }, people.count)
            // Side by side, each kind together.
            let ends = (lines(all[2], false) + lines(all[2], true)).map { $0.points.last!.x }
            XCTAssertTrue(ends == ends.sorted() || ends == ends.sorted(by: >), "\(ends)")
            // Far enough apart on the way that both colors show.
            let read = lines(all[2], false).flatMap(\.points)
            for line in lines(all[2], true) {
                XCTAssertGreaterThan(line.points[..<23].map { p in read.map { RiverLayout.distance($0, p) }.min()! }.max()!, 5)
            }
        }
    }

    /// Logen saw a skewed W: lines that swung out round the middle and back.
    func testNoLineOutSwingsPastItsRelayAndTheWholeFanIsBalanced() {
        for count in 1...9 {
            let write = (0..<count).map { "wss://w\($0).example.com" }
            for width: CGFloat in [402, 655] {
                let layout = RiverLayout(map(.init(write: write)), width: width), x = layout.core.x
                XCTAssertEqual(layout.outlets.map { $0.x - x }.reduce(0, +), 0, accuracy: 0.01)
                XCTAssertEqual(layout.outflow.map { $0.points[0].x - x }.reduce(0, +), 0, accuracy: 0.01)
                // Mirrored, and on a phone no line has to pass another's relay.
                for spot in layout.outlets {
                    XCTAssertTrue(layout.outlets.contains { abs($0.x + spot.x - 2 * x) < 0.01 && $0.y == spot.y })
                }
                XCTAssertEqual(Set(layout.outlets.map { Int(($0.x * 10).rounded()) }).count, count)
                for s in layout.outflow where count <= 7 {
                    for (i, spot) in layout.outlets.enumerated() where i != s.relay {
                        let end = s.points.firstIndex { $0.y >= layout.outlets[s.relay].y }!
                        let near = s.points[...end].map { RiverLayout.distance($0, spot) }.min()!
                        XCTAssertGreaterThan(near, 20, "\(count) relays, \(width) wide: \(s.relay) passes \(i)")
                    }
                }
                for s in layout.outflow {
                    let reach = max(RiverLayout.edge, abs(layout.outlets[s.relay].x - x) + 3)
                    let before = s.points.filter { $0.y <= layout.outlets[s.relay].y }
                    XCTAssertTrue(before.allSatisfy { abs($0.x - x) <= reach + 0.01 })
                }
            }
        }
    }

    /// The same rows as Android's river.
    func testFourAndFivePostingRelaysOnAPhone() {
        func spots(_ n: Int) -> [[CGFloat]] {
            let layout = RiverLayout(map(.init(write: (0..<n).map { "wss://w\($0).example.com" })), width: 402)
            return layout.outlets.map { [$0.x - 201, $0.y] }.sorted { ($0[1], $0[0]) < ($1[1], $1[0]) }
        }
        XCTAssertEqual(spots(4), [[-141, 606], [141, 606], [-70.5, 658], [70.5, 658]])
        XCTAssertEqual(spots(5), [[-141, 606], [0, 606], [141, 606], [-70.5, 658], [70.5, 658]])
    }

    func testDevicesFitInsideTheOpenShapeApartFromEachOther() {
        for count in 1...9 {
            let layout = RiverLayout(map(.init(), devices: count), width: 402)
            XCTAssertEqual(layout.devices.count, min(count, RiverLayout.maxDevices + 1))
            for (i, a) in layout.devices.enumerated() {
                // The flat sides are nearer than the corners.
                XCTAssertLessThan(RiverLayout.distance(a, layout.core) + RiverLayout.deviceRadius, RiverLayout.openRadius * cos(.pi / 10))
                for b in layout.devices.dropFirst(i + 1) {
                    XCTAssertGreaterThan(RiverLayout.distance(a, b), RiverLayout.coreRadius + RiverLayout.deviceRadius)
                }
            }
        }
    }

    func testAReaderOfYourPostsSitsPastTheRelayNotBeforeIt() {
        let layout = RiverLayout(busy, width: 402)
        for s in layout.outflow {
            for d in s.people { XCTAssertGreaterThanOrEqual(s.spot(at: d).point.y, layout.outlets[s.relay].y - 1) }
        }
    }

    /// One circle for each relay on top of Messages, in its order, with its groups inside.
    func testACircleIsAGroupRelayNotAGroup() {
        func chat(_ relay: String, _ id: String, _ name: String, at: Int) -> MessagesChat {
            var chat = MessagesChat(ref: GroupRef(relayURL: "wss://" + relay, groupId: id), name: name)
            chat.lastAt = at
            return chat
        }
        let rows = MessagesRelay.list([chat("a.example.com", "1", "Zebra", at: 5), chat("b.example.com", "2", "Darn", at: 9),
                                       chat("a.example.com", "3", "Apple", at: 2)],
                                      requested: [GroupRef(relayURL: "wss://c.example.com", groupId: "4")],
                                      name: { $0 == "wss://a.example.com" ? "Alpha" : GroupRef(relayURL: $0, groupId: "").host },
                                      icon: { _ in nil })
        let members = ["1": ["ann", "bob"], "2": ["ann"]]
        let map = RiverMap(groupRelays: rows.map {
            RiverMap.GroupRelay($0, members: { members[$0.groupId] }, shown: { $0.replacingOccurrences(of: "Darn", with: "D***") })
        }, devices: [.init(id: "this", name: "This iPhone", icon: "iphone", status: "You're here", inReach: true)])
        XCTAssertEqual(map.groupRelays.map(\.id), rows.map(\.url))
        XCTAssertEqual(map.groupRelays.map(\.name), ["b.example.com", "Alpha", "c.example.com"])
        XCTAssertEqual(map.groupRelays.map { $0.groups.map(\.name) }, [["D***"], ["Zebra", "Apple"], []])
        XCTAssertEqual(map.groupRelays[1].groups.map(\.people), [2, nil])
        XCTAssertEqual(map.groupRelays[1].people, ["ann", "bob"])
        XCTAssertEqual(RiverLayout(map, width: 402).groups.count, 3)
        XCTAssertEqual(map.groupRelays.map(RiverMap.line), ["1 group", "2 groups on a.example.com", "Waiting to join a group"])
        XCTAssertTrue(map.summary.contains("3 group relays"), map.summary)
    }

    func testGroupsFillBothSidesWithoutTouchingEachOtherOrTheOpenShape() {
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
                    XCTAssertGreaterThan(RiverLayout.distance(a.center, layout.core), a.radius + RiverLayout.openRadius)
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
