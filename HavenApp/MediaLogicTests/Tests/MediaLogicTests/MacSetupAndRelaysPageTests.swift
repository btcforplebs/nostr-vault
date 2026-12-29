import XCTest

/// Two Mac faults no test could see: a Mac that was just set up didn't sync
/// until it was opened again, and Settings › Relays was empty. The app can't
/// be built here, so this pins how both are wired.
final class MacSetupAndRelaysPageTests: XCTestCase {
    func testTheMacWatchesForCopiesBeforeSetupIsDoneToo() throws {
        let app = try AppSource.read("App/AppDelegate.swift")
        XCTAssertEqual(app.components(separatedBy: "MeshCopyV2Service.shared.startWatching()").count, 2, "started once")
        let start = try XCTUnwrap(app.range(of: "MeshCopyV2Service.shared.startWatching()"))
        let setup = try XCTUnwrap(app.range(of: "if !ConfigService.shared.config.hasCompletedSetup {"))
        XCTAssertLessThan(start.lowerBound, setup.lowerBound, "not only when setup was done at launch")
    }

    func testTheRelaysPageIsNoListOnTheMac() throws {
        let list = try AppSource.part(of: "Views/RelayMatrixView.swift", from: "private var list: some View {", to: "#else")
        XCTAssertTrue(list.contains("Form { sections }.groupedFormStyleCompat()"))
        XCTAssertFalse(list.contains("List {"))
    }
}
