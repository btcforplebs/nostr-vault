import XCTest
@testable import MediaLogic

/// Settings › Media Servers gets a Save button (Logen via Tod, 2026-11-08):
/// adding or removing a typed server, a suggestion or a mesh vault only
/// changes the list on screen, and Save publishes the kind 10063 once.
final class MediaServersDraftTests: XCTestCase {
    private let a = "https://a.example.com"
    private let b = "https://b.example.com"
    private let vault = "fipsmesh://npub1vault/"
    private let other = "fipsmesh://npub1other/"

    func testOpensWithNoChanges() {
        let draft = MediaServersDraft(mirrors: [a])
        XCTAssertFalse(draft.hasChanges)
        XCTAssertEqual(draft.changeCount, 0)
        XCTAssertEqual(draft.mirrors, [a])
    }

    func testTypedAddIsNormalizedAndUnsaved() {
        var draft = MediaServersDraft(mirrors: [a])
        XCTAssertTrue(draft.addMirror("  b.example.com// "))
        XCTAssertEqual(draft.mirrors, [a, b])
        XCTAssertEqual(draft.savedMirrors, [a])
        XCTAssertEqual(draft.changeCount, 1)
        XCTAssertFalse(draft.addMirror(b), "already on the list")
        XCTAssertFalse(draft.addMirror("   "), "empty entry")
    }

    func testHttpIsKept() {
        XCTAssertEqual(MediaServersDraft.normalized("http://box.local/"), "http://box.local")
    }

    func testRemoveThenAddBackIsNoChange() {
        var draft = MediaServersDraft(mirrors: [a, b])
        draft.removeMirror(a)
        XCTAssertEqual(draft.changeCount, 1)
        draft.addMirror(a)
        XCTAssertEqual(draft.changeCount, 0, "same servers as saved")
    }

    func testMeshAddAndRemoveAreUnsaved() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.setMesh(vault, listed: true, published: false)
        draft.setMesh(other, listed: false, published: true)
        XCTAssertEqual(draft.changeCount, 2)
        XCTAssertTrue(draft.shownListed(vault, published: false))
        XCTAssertFalse(draft.shownListed(other, published: true))
        XCTAssertEqual(draft.savePlan.meshAdd, [vault])
        XCTAssertEqual(draft.savePlan.meshRemove, [other])
    }

    func testMeshUndoBeforeSaveLeavesNothingToPublish() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.setMesh(vault, listed: true, published: false)
        draft.setMesh(vault, listed: false, published: false)
        XCTAssertFalse(draft.hasChanges)
        XCTAssertEqual(draft.savePlan.meshAdd, [])
        XCTAssertEqual(draft.savePlan.meshRemove, [])
    }

    /// One Save carries the typed servers and every mesh change together.
    func testSavePlanCarriesEverything() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.addMirror(b)
        draft.removeMirror(a)
        draft.setMesh(vault, listed: true, published: false)
        let plan = draft.savePlan
        XCTAssertEqual(plan, .init(mirrors: [b], mirrorsChanged: true, meshAdd: [vault], meshRemove: []))
    }

    func testMeshOnlySaveDoesNotRewriteTypedServers() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.setMesh(vault, listed: true, published: false)
        XCTAssertFalse(draft.savePlan.mirrorsChanged)
    }

    /// After Save there is nothing unsaved; the mesh row keeps showing the
    /// saved choice until the published list shows it.
    func testDidSaveClearsChangesAndAwaitsPublish() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.addMirror(b)
        draft.setMesh(vault, listed: true, published: false)
        draft.didSave()
        XCTAssertFalse(draft.hasChanges)
        XCTAssertEqual(draft.savedMirrors, [a, b])
        XCTAssertTrue(draft.shownListed(vault, published: false))
        draft.publishedListChanged()
        XCTAssertFalse(draft.shownListed(vault, published: false))
        XCTAssertTrue(draft.shownListed(vault, published: true))
    }

    func testDiscardRestoresSaved() {
        var draft = MediaServersDraft(mirrors: [a])
        draft.addMirror(b)
        draft.setMesh(vault, listed: true, published: false)
        draft.discard()
        XCTAssertFalse(draft.hasChanges)
        XCTAssertEqual(draft.mirrors, [a])
        XCTAssertFalse(draft.shownListed(vault, published: false))
    }

    func testOutsideChangeFollowedOnlyWithoutEdits() {
        var clean = MediaServersDraft(mirrors: [a])
        clean.savedMirrorsChanged([a, b])
        XCTAssertEqual(clean.mirrors, [a, b])
        XCTAssertFalse(clean.hasChanges)

        var edited = MediaServersDraft(mirrors: [a])
        edited.removeMirror(a)
        edited.savedMirrorsChanged([a, b])
        XCTAssertEqual(edited.mirrors, [], "unsaved edits are kept")
    }

    // MARK: - Wiring (the views pull in the whole app; read their source)

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func body(of function: String, in src: String) throws -> String {
        let start = try XCTUnwrap(src.range(of: function), "\(function) missing")
        let rest = src[start.upperBound...]
        let end = try XCTUnwrap(rest.range(of: "\n    }\n")).lowerBound
        return String(rest[..<end])
    }

    private func count(_ needle: String, in src: String) -> Int {
        src.components(separatedBy: needle).count - 1
    }

    /// The page publishes the 10063 in one place, Save, and only through the draft.
    func testOnlySavePublishes() throws {
        let src = try source("HavenApp/Views/Settings/BlossomSettingsView.swift")
        XCTAssertEqual(count("publishServerList(", in: src), 1)
        let save = try body(of: "private func save() -> Bool {", in: src)
        XCTAssertTrue(save.contains("publish(plan)"))
        // Save's publish and its Try again share one call, which reports back.
        let publish = try body(of: "private func publish(_ plan: MediaServersDraft.SavePlan) {", in: src)
        XCTAssertTrue(publish.contains("NostrService.shared.publishServerList(meshAdd: plan.meshAdd, meshRemove: plan.meshRemove) { outcome in"))
        XCTAssertTrue(publish.contains("publishOutcome = outcome"))
        // No public server left: refused before anything is stored.
        let check = try XCTUnwrap(save.range(of: "leavesNoPublicServer")).lowerBound
        let store = try XCTUnwrap(save.range(of: "configService.config.blossomMirrors = plan.mirrors")).lowerBound
        XCTAssertLessThan(check, store)
        XCTAssertEqual(count("blossomMirrors = ", in: src), 1, "typed servers are stored only by Save")
        XCTAssertFalse(src.contains("blossomMirrors.append("))
        XCTAssertFalse(src.contains("blossomMirrors.removeAll("))
        XCTAssertTrue(save.contains("configService.config.blossomMirrors = plan.mirrors"))
        XCTAssertTrue(save.contains("configService.save()"))
        let add = try body(of: "private func addMirror(_ typed: String) {", in: src)
        XCTAssertFalse(add.contains("configService"), "Add only changes the draft")
    }

    /// Your Vaults on the Mesh never publishes by itself.
    func testMeshSectionDoesNotPublish() throws {
        let src = try source("HavenApp/Views/Settings/MeshMediaServersSection.swift")
        XCTAssertFalse(src.contains("publishServerList"))
        XCTAssertTrue(src.contains("@Binding var draft: MediaServersDraft"))
        XCTAssertTrue(src.contains("draft.setMesh("))
    }

    /// Leaving with unsaved changes asks: Back on a stack, Done on a sheet,
    /// a sidebar row on Mac and iPad.
    func testLeavingAsks() throws {
        let page = try source("HavenApp/Views/Settings/BlossomSettingsView.swift")
        XCTAssertTrue(page.contains(".navigationBarBackButtonHidden(pushed && draft.hasChanges)"))
        XCTAssertTrue(page.contains(".interactiveDismissDisabled(draft.hasChanges)"))
        XCTAssertTrue(page.contains("Button(\"Save\")"))
        XCTAssertTrue(page.contains("Button(\"Discard\", role: .destructive)"))
        let settings = try source("HavenApp/Views/Settings/SettingsView.swift")
        XCTAssertEqual(count("MediaServersLeaveGuard.leaveSettings(go)", in: settings), 2, "the Mac's rows and the iPad's")
        XCTAssertTrue(try source("HavenApp-iOS/Shell/AccountTabHoldItem.swift")
            .contains("Button(\"Close\") { MediaServersLeaveGuard.leaveSettings { sheets.open = nil } }"))
        XCTAssertTrue(try source("HavenApp/Views/Profile/MyProfileView.swift")
            .contains("Button(\"Close\") { MediaServersLeaveGuard.leaveSettings { showingSettings = false } }"))
        XCTAssertEqual(count("selectedTab = ", in: settings), 2, "every sidebar switch goes through select(_:)")
        for host in ["HavenApp/Views/Compose/UploadServersLink.swift", "HavenApp/Views/MediaGallery/MediaGalleryView.swift"] {
            let src = try source(host)
            XCTAssertTrue(src.contains("BlossomSettingsView(pushed: false)"), host)
            XCTAssertTrue(src.contains("MediaServersLeaveGuard.shared.requestLeave {"), host)
        }
    }

    /// Save on the way out: a refused one keeps the page and the edits.
    func testARefusedSaveStaysOnThePage() throws {
        let page = try source("HavenApp/Views/Settings/BlossomSettingsView.swift")
        XCTAssertTrue(page.contains("if save() { leaveGuard.proceed() } else { leaveGuard.cancel() }"))
        let refused = try XCTUnwrap(page.range(of: "publishOutcome = .noPublicServer"))
        XCTAssertTrue(page[refused.upperBound...].prefix(80).contains("return false"))
    }

    /// Settings › Relays asks the same way, also when the page is left from outside.
    func testLeavingRelaysAsksToo() throws {
        let page = try source("HavenApp/Views/RelayMatrixView.swift")
        XCTAssertTrue(page.contains("MediaServersLeaveGuard.relays"))
        XCTAssertTrue(page.contains(".interactiveDismissDisabled(changes > 0)"))
        XCTAssertTrue(page.contains("leaveGuard.hasChanges = unsaved"))
        XCTAssertTrue(page.contains("confirmingDiscard || leaveGuard.pendingLeave != nil"))
    }

    /// The Mac shows Relays and Media Servers on one page: both are asked,
    /// one after the other, before it closes.
    @MainActor
    func testBothPagesAreAskedInTurn() {
        let media = MediaServersLeaveGuard.shared, relays = MediaServersLeaveGuard.relays
        defer { for page in [media, relays] { page.cancel(); page.hasChanges = false } }
        var left = 0
        MediaServersLeaveGuard.leaveSettings { left += 1 }
        XCTAssertEqual(left, 1, "nothing unsaved: leaves at once")

        media.hasChanges = true
        relays.hasChanges = true
        MediaServersLeaveGuard.leaveSettings { left += 1 }
        XCTAssertNotNil(media.pendingLeave)
        XCTAssertNil(relays.pendingLeave)
        media.proceed()
        XCTAssertNotNil(relays.pendingLeave)
        XCTAssertEqual(left, 1)
        relays.proceed()
        XCTAssertEqual(left, 2)

        relays.hasChanges = true
        MediaServersLeaveGuard.leaveSettings { left += 1 }
        relays.cancel()
        XCTAssertEqual(left, 2, "Keep editing stays")
    }
}
