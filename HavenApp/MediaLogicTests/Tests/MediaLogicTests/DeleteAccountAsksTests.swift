import XCTest

/// Deleting an account deletes its key, so every way there goes through the
/// Delete Account page, where DELETE is typed. A swipe in Settings › Accounts
/// used to call `removeAccount` at once. The screens can't be built here, so
/// this reads their source.
final class DeleteAccountAsksTests: XCTestCase {
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testOnlyTheDeleteAccountPageRemovesAnAccount() throws {
        var callers: Set<String> = []
        for dir in ["HavenApp", "HavenApp-iOS"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: Self.app.appendingPathComponent(dir), includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" {
                if try String(contentsOf: url, encoding: .utf8).contains(".removeAccount(npub:") { callers.insert(url.lastPathComponent) }
            }
        }
        XCTAssertEqual(callers, ["DeleteAccountView.swift"])
    }

    func testThePageDeletesOnlyOnceDeleteIsTyped() throws {
        let page = try String(contentsOf: Self.app.appendingPathComponent("HavenApp/Views/Settings/DeleteAccountView.swift"), encoding: .utf8)
        let body = try XCTUnwrap(page.components(separatedBy: "private func delete() {").last)
        let asked = try XCTUnwrap(body.range(of: "guard LeaveNostr.confirms(typed), !working else { return }"))
        let gone = try XCTUnwrap(body.range(of: ".removeAccount(npub:"))
        XCTAssertLessThan(asked.lowerBound, gone.lowerBound)
    }

    func testASwipeOpensThatPageAndLeavesTheRow() throws {
        let list = try String(contentsOf: Self.app.appendingPathComponent("HavenApp/Views/Settings/AccountsSettingsView.swift"), encoding: .utf8)
        XCTAssertFalse(list.contains(".onDelete {"))
        XCTAssertTrue(list.contains("allowsFullSwipe: false"))
        XCTAssertTrue(list.contains("DeleteAccountView(configService: configService, npub: item.id)"))
    }
}
