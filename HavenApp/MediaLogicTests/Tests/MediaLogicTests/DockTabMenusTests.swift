import XCTest
@testable import MediaLogic

final class DockTabMenusTests: XCTestCase {
    private let gang = GroupRef(relayURL: "wss://gang.nostrvault.app", groupId: "abc123")
    private let other = GroupRef(relayURL: "wss://groups.example", groupId: "g1")

    // MARK: Messages

    func testMessagesMenuIsDMThenEachGroupInOrder() {
        let items = MessagesDockMenu.items(
            directUnread: false,
            groups: [.init(ref: gang, name: "Gang", unread: false),
                     .init(ref: other, name: "Other", unread: false)],
            showing: nil)
        XCTAssertEqual(items.map(\.title), ["DM", "Gang", "Other"])
        XCTAssertEqual(items.first?.id, MessagesDockMenu.directID)
        XCTAssertFalse(items.contains(where: \.dividerBelow))
    }

    func testMessagesMenuDotsOnlyWhatIsUnread() {
        let items = MessagesDockMenu.items(
            directUnread: true,
            groups: [.init(ref: gang, name: "Gang", unread: false),
                     .init(ref: other, name: "Other", unread: true)],
            showing: nil)
        XCTAssertEqual(items.map(\.unread), [true, false, true])
    }

    func testMessagesMenuWithNoGroupsIsDMAlone() {
        let items = MessagesDockMenu.items(directUnread: false, groups: [], showing: .groups)
        XCTAssertEqual(items.map(\.title), ["DM"])
        XCTAssertFalse(items[0].current)
    }

    func testDMIsCurrentOnlyWhileItShows() {
        func dmCurrent(_ showing: MessagesTab?) -> Bool {
            MessagesDockMenu.items(directUnread: false, groups: [.init(ref: gang, name: "Gang", unread: false)],
                                   showing: showing)[0].current
        }
        XCTAssertTrue(dmCurrent(.direct))
        XCTAssertFalse(dmCurrent(.groups))
        XCTAssertFalse(dmCurrent(nil))
    }

    func testMessagesPickRoundTrips() {
        let items = MessagesDockMenu.items(
            directUnread: false,
            groups: [.init(ref: gang, name: "Gang", unread: false),
                     .init(ref: other, name: "Other", unread: false)],
            showing: nil)
        let refs = [gang, other]
        XCTAssertEqual(items.map { MessagesDockMenu.pick($0.id, groups: refs) },
                       [.direct, .group(gang), .group(other)])
    }

    func testPickOfAGroupThatLeftIsNil() {
        let id = MessagesDockMenu.items(directUnread: false, groups: [.init(ref: gang, name: "Gang", unread: false)],
                                        showing: nil)[1].id
        XCTAssertNil(MessagesDockMenu.pick(id, groups: [other]))
        XCTAssertNil(MessagesDockMenu.pick("nonsense", groups: [gang]))
    }

    func testSameGroupIdOnTwoRelaysStaysApart() {
        let twin = GroupRef(relayURL: "wss://groups.example", groupId: "abc123")
        let items = MessagesDockMenu.items(
            directUnread: false,
            groups: [.init(ref: gang, name: "A", unread: false), .init(ref: twin, name: "B", unread: false)],
            showing: nil)
        XCTAssertEqual(MessagesDockMenu.pick(items[2].id, groups: [gang, twin]), .group(twin))
    }

    // MARK: WoT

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
}
