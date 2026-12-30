import XCTest
@testable import MediaLogic

final class DockTabMenusTests: XCTestCase {
    private let trail = "wss://trail.example"
    private let harbor = "wss://harbor.example"

    // MARK: Messages

    private func rows(_ unread: [Bool] = [false, false]) -> [MessagesDockMenu.RelayRow] {
        [.init(url: trail, name: "Trailhead", unread: unread[0]), .init(url: harbor, name: "Harbor House", unread: unread[1])]
    }

    func testMessagesMenuIsMessagesThenEachRelayInOrder() {
        let items = MessagesDockMenu.items(directUnread: false, relays: rows(), showing: nil)
        XCTAssertEqual(items.map(\.title), ["Messages", "Trailhead", "Harbor House"])
        XCTAssertEqual(items.map(\.dividerBelow), [false, true, false], "one line, between Messages and the relays")
        XCTAssertEqual(items.map(\.isRelay), [false, true, true])
    }

    func testMessagesMenuDotsOnlyWhatIsUnread() {
        XCTAssertEqual(MessagesDockMenu.items(directUnread: true, relays: rows([false, true]), showing: nil).map(\.unread),
                       [true, false, true])
    }

    func testMessagesMenuWithNoRelaysIsMessagesAlone() {
        XCTAssertEqual(MessagesDockMenu.items(directUnread: false, relays: [], showing: .inbox).map(\.title), ["Messages"])
    }

    func testWhatIsOnScreenIsMarked() {
        func current(_ showing: MessagesDockMenu.Pick?) -> [Bool] {
            MessagesDockMenu.items(directUnread: false, relays: rows(), showing: showing).map(\.current)
        }
        XCTAssertEqual(current(.inbox), [true, false, false])
        XCTAssertEqual(current(.relay(harbor)), [false, false, true])
        XCTAssertEqual(current(nil), [false, false, false])
    }

    func testMessagesPickRoundTrips() {
        let items = MessagesDockMenu.items(directUnread: false, relays: rows(), showing: nil)
        XCTAssertEqual(items.map { MessagesDockMenu.pick($0.id, relays: [trail, harbor]) },
                       [.inbox, .relay(trail), .relay(harbor)])
        XCTAssertNil(MessagesDockMenu.pick(items[1].id, relays: [harbor]), "it left the list")
        XCTAssertNil(MessagesDockMenu.pick("nonsense", relays: [trail]))
    }

    // MARK: WoT

    // MARK: Room (17 groups ran off the top, Logen 2026-12-06)

    private func manyRelays(_ n: Int, unread: Set<Int> = []) -> [MessagesDockMenu.RelayRow] {
        (0..<n).map { .init(url: "wss://g\($0).example", name: "G\($0)", unread: unread.contains($0)) }
    }

    func testEveryRelayShowsWhenTheyFit() {
        let rows = MessagesDockMenu.items(directUnread: false, relays: manyRelays(5), showing: nil, maxRows: 6)
        XCTAssertEqual(rows.map(\.title), ["Messages", "G0", "G1", "G2", "G3", "G4"])
    }

    func testTooManyRelaysNeverPassTheCapAndKeepTheUnread() {
        let rows = MessagesDockMenu.items(directUnread: false, relays: manyRelays(17, unread: [3, 15, 16]), showing: nil, maxRows: 5)
        XCTAssertEqual(rows.map(\.title), ["Messages", "G0", "G3", "G15", "G16"])
        XCTAssertFalse(rows[0].unread)
    }

    func testMessagesCarriesTheDotOfARelayLeftOut() {
        let rows = MessagesDockMenu.items(directUnread: false, relays: manyRelays(17, unread: [1, 2, 9]), showing: nil, maxRows: 3)
        XCTAssertEqual(rows.map(\.title), ["Messages", "G1", "G2"])
        XCTAssertTrue(rows[0].unread)
    }

    func testRoomRows() {
        // iPhone 17 Pro: dock top ~790 pt, safe-area top 62 -> 728 pt of room.
        XCTAssertEqual(DockMenuRoom.rows(room: 728), 15)
        XCTAssertEqual(DockMenuRoom.rows(room: 44 * 3 + DockMenuRoom.chrome - 2), 3)
        XCTAssertEqual(DockMenuRoom.rows(room: 0), 3)
    }

    func testWOTLevelsWithoutVouchesOrHops() {
        XCTAssertEqual(WOTDockMenu.layers(hasVouches: false, unlockedHops: []), [.everyone, .following])
    }

    func testWOTLevelsAddHop2WithVouchesAndOnlyUnlockedHops() {
        XCTAssertEqual(WOTDockMenu.layers(hasVouches: true, unlockedHops: [3, 5]),
                       [.everyone, .following, .close, .hop3, .hop5])
    }

    func testWOTMenuIsLevelsThenSearchOnTopPastALine() {
        let items = WOTDockMenu.items(layers: [.everyone, .following, .close], current: .following)
        XCTAssertEqual(items.map(\.title), ["Everyone", "Following", "Hop 2", "Search"])
        XCTAssertEqual(items.map(\.current), [false, true, false, false])
        XCTAssertEqual(items.map(\.dividerBelow), [false, false, false, true])
    }

    func testWOTMenuOffTheTabMarksNothingCurrent() {
        let items = WOTDockMenu.items(layers: [.everyone, .following], current: nil)
        XCTAssertFalse(items.contains(where: \.current))
    }

    func testWOTPickRoundTrips() {
        let layers = TrustMap.Layer.allCases
        let items = WOTDockMenu.items(layers: layers, current: nil)
        XCTAssertEqual(items.map { WOTDockMenu.pick($0.id) }, layers.map(WOTDockMenu.Pick.layer) + [.search])
        XCTAssertNil(WOTDockMenu.pick("layer:nowhere"))
        XCTAssertNil(WOTDockMenu.pick("nonsense"))
    }

    // MARK: Thumb placement

    /// iPhone 16 Pro width: 402pt, a 180pt menu.
    private func x(_ finger: Double, width: Double = 180, minX: Double = 0, maxX: Double = 402) -> Double {
        DockMenuPlacement.centerX(fingerX: finger, menuWidth: width, screenMinX: minX, screenMaxX: maxX)
    }

    func testMenuCentersOnTheFinger() {
        XCTAssertEqual(x(201), 201)
        XCTAssertEqual(x(150), 150)
        XCTAssertEqual(x(260), 260)
    }

    func testMenuStaysClearOfTheLeftEdge() {
        // Half of 180 plus the 12pt margin: the middle can come no closer than 102.
        XCTAssertEqual(x(40), 102)
        XCTAssertEqual(x(0), 102)
        XCTAssertEqual(x(102), 102)
    }

    func testMenuStaysClearOfTheRightEdge() {
        XCTAssertEqual(x(380), 300)
        XCTAssertEqual(x(402), 300)
        XCTAssertEqual(x(300), 300)
    }

    func testScreenOffsetIsHonored() {
        // A screen (or window) that starts at x 100, in global coordinates.
        XCTAssertEqual(x(110, minX: 100, maxX: 502), 202)
        XCTAssertEqual(x(500, minX: 100, maxX: 502), 400)
        XCTAssertEqual(x(300, minX: 100, maxX: 502), 300)
    }

    func testMenuWiderThanTheScreenSitsInTheMiddle() {
        XCTAssertEqual(x(10, width: 400), 201)
        XCTAssertEqual(x(390, width: 400), 201)
        // Exactly fits: one legal middle.
        XCTAssertEqual(x(10, width: 378), 201)
    }

    func testCustomMargin() {
        XCTAssertEqual(DockMenuPlacement.centerX(fingerX: 0, menuWidth: 100, screenMinX: 0, screenMaxX: 400, margin: 0), 50)
    }
}
