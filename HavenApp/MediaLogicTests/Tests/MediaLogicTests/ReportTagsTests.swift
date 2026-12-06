import XCTest
@testable import MediaLogic

/// NIP-56: the report type is the 3rd entry of the e/p tag being reported,
/// never a separate `reason` tag.
final class ReportTagsTests: XCTestCase {
    let id = String(repeating: "e", count: 64)
    let who = String(repeating: "a", count: 64)

    func testNoteReportPutsTypeOnETag() {
        XCTAssertEqual(ReportTags.event(id: id, pubkey: who, reason: "spam"), [["e", id, "spam"], ["p", who]])
    }

    func testUserReportPutsTypeOnPTag() {
        XCTAssertEqual(ReportTags.user(pubkey: who, reason: "impersonation"), [["p", who, "impersonation"]])
    }

    func testNoSeparateReasonTag() {
        for reason in ["spam", "nudity", "violence", "illegal", "impersonation", "other", ""] {
            let all = ReportTags.event(id: id, pubkey: who, reason: reason) + ReportTags.user(pubkey: who, reason: reason)
            XCTAssertFalse(all.contains { $0.first == "reason" }, reason)
            XCTAssertTrue(all.allSatisfy { $0.first == "e" || $0.first == "p" }, reason)
        }
    }

    func testDialogReasonsMapToNip56Types() {
        XCTAssertEqual(ReportTags.type(for: "nudity"), "nudity")
        XCTAssertEqual(ReportTags.type(for: "illegal"), "illegal")
        XCTAssertEqual(ReportTags.type(for: "other"), "other")
        XCTAssertEqual(ReportTags.type(for: "violence"), "other", "NIP-56 has no violence type")
        XCTAssertEqual(ReportTags.type(for: ""), "other")
        XCTAssertEqual(ReportTags.type(for: " Spam "), "spam")
        XCTAssertEqual(ReportTags.user(pubkey: who, reason: "violence"), [["p", who, "other"]])
    }
}
