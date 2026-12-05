import XCTest
@testable import MediaLogic

/// V-A11: the result sections are grouped once, in order, and say the same
/// as filtering every note per section.
final class VaultSearchSectionsTests: XCTestCase {
    func testGroupsMatchThePerSectionFilter() {
        let kinds = [1, 30023, 20, 1, 22, 9802, 34235, 30023]
        let items = kinds.enumerated().map { (id: $0.offset, kind: $0.element) }
        let groups = VaultSearchLogic.bySection(items, kind: \.kind)
        for section in VaultSearchLogic.Section.allCases {
            let filtered = items.filter { VaultSearchLogic.section(forKind: $0.kind) == section }.map(\.id)
            XCTAssertEqual(groups[section]?.map(\.id) ?? [], filtered, "\(section)")
        }
        XCTAssertEqual(groups[.notes]?.map(\.id), [0, 3, 5])
    }

    func testHashtagsAndLinksStillFoundWithTheSharedRegexes() {
        XCTAssertEqual(VaultSearchLogic.hashtagsInText("a #Bitcoin and #nostr"), ["bitcoin", "nostr"])
        XCTAssertEqual(VaultSearchLogic.hashtagsInText("again #Zap"), ["zap"])
        let links = VaultSearchLogic.links(notes: [("a", "see https://x.y/a."), ("b", "and http://z.w/b")])
        XCTAssertEqual(links.map(\.url), ["https://x.y/a", "http://z.w/b"])
    }
}
