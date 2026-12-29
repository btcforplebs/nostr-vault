import XCTest
@testable import MediaLogic

/// Your devices: one list where a desktop Vault is a computer, one wording
/// for connected, and the plain kind names (NV_V35_DEVICES_DASHBOARD_FLOW §2, §4).
final class DevicesPageLogicTests: XCTestCase {
    private let mac = MeshDevice(npub: "npub1mac", name: "Studio", role: .mac)
    private let mac2 = MeshDevice(npub: "npub1mac2", name: "", role: .mac)
    private let spare = MeshDevice(npub: "npub1spare", name: "", role: .homeVault)
    private let phone = MeshDevice(npub: "npub1phone", name: "iPad", role: .phone)
    private let browser = MeshDevice(npub: "npub1web", name: "", role: .browser)
    private let now = 1_800_000_000

    func testAVaultAndItsDeviceAreOneRow() {
        let vault = DesktopVault(id: "v1", name: "Old name", kind: .mac, meshNpub: "npub1mac", order: 0)
        let rows = DevicesPageLogic.entries(devices: [phone, mac], vaults: [vault])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].id, "npub1mac")
        XCTAssertEqual(rows[0].vault?.id, "v1")
        XCTAssertEqual(rows[0].name, "Studio")
        XCTAssertEqual(rows[1].id, "npub1phone")
    }

    func testComputersComeFirstInVaultOrderThenTheRest() {
        let web = DesktopVault(id: "w", name: "", kind: .box, httpsURL: "https://box.example.com", order: 0)
        let v = DesktopVault(id: "v", name: "", kind: .mac, meshNpub: "npub1mac", order: 1)
        let rows = DevicesPageLogic.entries(devices: [spare, phone, mac2, mac], vaults: [v, web])
        XCTAssertEqual(rows.map(\.id), ["vault:w", "npub1mac", "npub1mac2", "npub1spare", "npub1phone"])
        XCTAssertEqual(rows[0].kind, .homeBox)
        XCTAssertEqual(rows[0].name, "box.example.com")
        XCTAssertNil(rows[0].meshNpub)
    }

    func testKindsArePlainWords() {
        XCTAssertEqual(DevicesPageLogic.kind(role: .mac, vaultKind: nil).label, "Computer")
        XCTAssertEqual(DevicesPageLogic.kind(role: .mac, vaultKind: .linux).label, "Computer")
        XCTAssertEqual(DevicesPageLogic.kind(role: .mac, vaultKind: .box).label, "Home box")
        XCTAssertEqual(DevicesPageLogic.kind(role: .homeVault, vaultKind: nil).label, "Spare phone")
        XCTAssertEqual(DevicesPageLogic.kind(role: .phone, vaultKind: nil).label, "Phone or tablet")
        XCTAssertEqual(DevicesPageLogic.kind(role: .browser, vaultKind: nil).label, "Browser")
        // An unnamed device goes by its kind, not the old role words.
        XCTAssertEqual(DevicesPageLogic.Entry(device: spare, vault: nil).name, "Spare phone")
    }

    func testNoLabelUsesJargon() {
        let kinds: [DevicesPageLogic.Kind] = [.computer, .homeBox, .phone, .sparePhone, .browser]
        let words = kinds.flatMap { [$0.label, $0.blurb, DevicesPageLogic.removeFooter($0)] }
            + [DevicesPageLogic.linkLine(enabled: true, running: true, starting: false, connected: 1, total: 2, blocked: true)]
        for text in words.map({ $0.replacingOccurrences(of: "Nostr Vault", with: "") }) {
            for jargon in ["mesh", "Mesh", "vault", "Vault", "npub", "FIPS", "sync", "in reach"] {
                XCTAssertFalse(text.contains(jargon), "\"\(text)\" says \(jargon)")
            }
        }
    }

    func testStatusHasOneWording() {
        XCTAssertEqual(DevicesPageLogic.status(connected: true, copyingPercent: nil, copying: false, lastSeen: nil, now: now).text, "Connected")
        XCTAssertEqual(DevicesPageLogic.status(connected: true, copyingPercent: 40, copying: true, lastSeen: nil, now: now).text, "Copying… 40%")
        let seen = DevicesPageLogic.status(connected: false, copyingPercent: nil, copying: false, lastSeen: now - 7200, now: now)
        XCTAssertEqual(seen.text, "Last seen 2 h ago")
        XCTAssertFalse(seen.on)
        XCTAssertEqual(DevicesPageLogic.status(connected: nil, copyingPercent: nil, copying: false, lastSeen: nil, now: now).text, "Not connected")
    }

    func testDetailLine() {
        XCTAssertEqual(DevicesPageLogic.detail(.computer, copiedAt: now - 300, waiting: nil, now: now), "Computer · copied 5 min ago")
        XCTAssertEqual(DevicesPageLogic.detail(.computer, copiedAt: nil, waiting: nil, now: now), "Computer")
        XCTAssertEqual(DevicesPageLogic.detail(.sparePhone, copiedAt: nil, waiting: 12, now: now), "Spare phone · 12 waiting")
        XCTAssertEqual(DevicesPageLogic.detail(.phone, copiedAt: now, waiting: 3, now: now), "Phone or tablet")
    }

    func testOnlyAVaultMoveChangesTheOrder() {
        let a = DevicesPageLogic.Entry(device: nil, vault: DesktopVault(id: "a", name: "", httpsURL: "https://a.example", order: 0))
        let b = DevicesPageLogic.Entry(device: nil, vault: DesktopVault(id: "b", name: "", httpsURL: "https://b.example", order: 1))
        let p = DevicesPageLogic.Entry(device: phone, vault: nil)
        XCTAssertNil(DevicesPageLogic.vaultOrder(after: [a, p, b], before: [a, b, p]))
        XCTAssertEqual(DevicesPageLogic.vaultOrder(after: [b, a, p], before: [a, b, p]), ["b", "a"])
    }

    func testCopyLineSaysCopy() {
        let row = MeshSyncStatus.Row(npub: "n", name: "Studio", lastLine: "Last synced 5 min ago", state: .upToDate, stateLine: "Up to date")
        XCTAssertEqual(DevicesPageLogic.copyLine(row), "Up to date · copied 5 min ago")
        XCTAssertNil(DevicesPageLogic.copyLine(nil))
        XCTAssertTrue(DevicesPageLogic.Kind.phone.copies, "a paired phone has Copy now too")
        XCTAssertFalse(DevicesPageLogic.Kind.browser.copies)
        XCTAssertTrue(DevicesPageLogic.askLine(.no, name: "Pixel").hasPrefix("Pixel copies from this device"))
    }

    func testLinkLine() {
        XCTAssertEqual(DevicesPageLogic.linkLine(enabled: false, running: false, starting: false, connected: 0, total: 2, blocked: false),
                       "Off: your devices can't reach this one")
        XCTAssertEqual(DevicesPageLogic.linkLine(enabled: true, running: true, starting: false, connected: 1, total: 2, blocked: false),
                       "On · 1 of 2 connected")
    }

    func testOpenQuestionsUseTidysDefaults() {
        XCTAssertEqual(DevicesPageDefaults.helperAppName, "Vault Link")
        XCTAssertTrue(DevicesPageDefaults.linkSwitchInMoreOptions)
        XCTAssertFalse(DevicesPageDefaults.showHelperCard)
    }
}
