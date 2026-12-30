import XCTest
@testable import MediaLogic

/// My Relays' Save, shared with the relay river: the real `RelayListSaver`
/// and `RiverRelayEdit`, with stand-ins for the relays and the signer.
@MainActor
final class RelayListSaverTests: XCTestCase {
    private typealias Stub = RelayListSaverStub
    private typealias W = RiverEdits.Words
    private let owner = Bech32.encode(hrp: "npub", data: Data(repeating: 0x11, count: 32))!
    private let second = Bech32.encode(hrp: "npub", data: Data(repeating: 0x22, count: 32))!
    private let a = "wss://a.example.com", b = "wss://b.example.com", c = "wss://c.example.com", d = "wss://d.example.com"

    private var config: HavenConfig {
        get { ConfigService.shared.config }
        set { ConfigService.shared.config = newValue }
    }

    override func setUp() async throws {
        Stub.reset()
        var fresh = HavenConfig()
        fresh.ownerNpub = owner
        fresh.whitelistedNpubs = [second]
        fresh.feedRelays = [a, b, c]
        fresh.blastrRelays = [a, b, c]
        fresh.dmRelays = [a, b]
        config = fresh
        config.setRelayLists(AccountRelayLists(read: [d, a], write: [d, a], dms: [d, a]), for: second)
        // Another account and back: nothing of the last test's Saves is left.
        switchTo(second)
        switchTo("")
        ConfigService.shared.saves = 0
        Stub.published[owner] = published(read: [a, b, c], dms: [a, b])
        Stub.published[second] = published(read: [d, a], dms: [d, a])
    }

    override func tearDown() async throws { Stub.reset() }

    private func published(read: [String], dms: [String], at: Int64 = 100) -> RelayDraft.Published {
        RelayDraft.Published(read: read, write: read, dms: dms, relayListKnown: true, dmListKnown: true, relayListAt: at, dmListAt: at)
    }

    private func switchTo(_ npub: String) {
        config.activeAccountNpub = npub
        ConfigService.shared.activeAccountHexPubkey = HavenConfig.relayAccountKey(npub.isEmpty ? owner : npub)
    }

    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<2_000 where !done() { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(done(), what)
    }

    private func ready() async -> RiverRelayEdit {
        let edit = RiverRelayEdit()
        edit.look()
        await until("the lookup ends") { edit.phase != .checking }
        return edit
    }

    /// Looked up, changed and saved, or refused.
    private func save(_ change: @escaping (RelayDraft.State) -> RelayDraft.State) async -> (saved: Bool, edit: RiverRelayEdit) {
        let edit = await ready()
        var saved = false
        edit.save(change) { saved = true }
        await until("saved or refused") { saved || edit.refused != nil }
        return (saved, edit)
    }

    private func add(_ url: String) -> (RelayDraft.State) -> RelayDraft.State {
        { RiverEdits.adding(url, jobs: [.read, .write], to: $0) }
    }
    private func remove(_ url: String) -> (RelayDraft.State) -> RelayDraft.State { { RiverEdits.removing(url, from: $0) } }
    private func urls(_ tags: [[String]]) -> [String] { tags.map { $0[1] } }

    // MARK: Add and remove

    func testAddKeepsEveryOtherRelay() async {
        let result = await save(add(d))
        XCTAssertTrue(result.saved)
        await until("signed") { Stub.signed.count == 1 }
        XCTAssertEqual(urls(Stub.signed[0].tags), [a, b, c, d])
        XCTAssertEqual(Stub.signed[0].account, owner)
        XCTAssertTrue(Stub.signedInboxes.isEmpty, "the messages list didn't change")
        XCTAssertEqual(config.feedRelays, [a, b, c, d])
    }

    func testRemoveTakesItOutOfEveryListAndKeepsTheRest() async {
        let result = await save(remove(b))
        XCTAssertTrue(result.saved)
        await until("signed") { Stub.signed.count == 1 && Stub.signedInboxes.count == 1 }
        XCTAssertEqual(urls(Stub.signed[0].tags), [a, c])
        XCTAssertEqual(Stub.signedInboxes[0].relays, [a])
        XCTAssertEqual(config.feedRelays, [a, c])
        XCTAssertEqual(config.blastrRelays, [a, c])
        XCTAssertEqual(config.dmRelays, [a])
    }

    // MARK: Nothing is saved from a list that isn't loaded

    func testNothingCanBeSavedBeforeTheLookupEndsOrWhenItFails() async {
        Stub.published[owner] = RelayDraft.Published()
        let edit = RiverRelayEdit()
        edit.look()
        edit.save(remove(b)) { XCTFail("saved while checking") }
        XCTAssertNil(edit.state)
        await until("the lookup ends") { edit.phase != .checking }
        XCTAssertEqual(edit.phase, .unchecked)
        edit.save(remove(b)) { XCTFail("saved unchecked") }
        XCTAssertEqual(ConfigService.shared.saves, 0)
        XCTAssertTrue(Stub.signed.isEmpty)
        XCTAssertEqual(config.feedRelays, [a, b, c])
        // Check again, now that they answer.
        Stub.published[owner] = published(read: [a, b, c], dms: [a, b])
        edit.look()
        await until("ready") { edit.phase == .ready }
    }

    func testAListChangedElsewhereMeanwhileIsNotOverwritten() async {
        let edit = await ready()
        Stub.published[owner] = published(read: [a, b, c, "wss://new.example.com"], dms: [a, b], at: 200)
        edit.save(remove(b)) { XCTFail("saved over it") }
        await until("refused, and looked up again") { edit.refused != nil && edit.phase == .ready }
        XCTAssertTrue(edit.refused!.hasPrefix("Relay list not saved: it changed in another app"), edit.refused!)
        XCTAssertEqual(ConfigService.shared.saves, 0)
        XCTAssertTrue(Stub.signed.isEmpty)
        XCTAssertTrue(Stub.said.isEmpty, "said in the sheet, not in a toast")
        XCTAssertEqual(edit.state?.published.read.count, 4, "the next try starts from the new list")
    }

    func testAnAccountWithNoListAnywhereIsAskedOnce() async {
        Stub.published[owner] = RelayDraft.Published(relayListNoneFound: true, dmListNoneFound: true)
        let edit = await ready()
        XCTAssertEqual(edit.phase, .ready)
        edit.save(add(d)) { XCTFail("not asked") }
        XCTAssertEqual(edit.question, RelaysPageLogic.Words.noListConfirm)
        var saved = false
        edit.save(confirmed: true, add(d)) { saved = true }
        await until("saved") { saved && Stub.signed.count == 1 }
        XCTAssertEqual(urls(Stub.signed[0].tags), [d])
    }

    // MARK: One record of the last Save

    /// The page opens while the signer still has the river's Save.
    func testRemoveThenEditStraightAway() async {
        Stub.waiting = []
        let removed = await save(remove(b))
        XCTAssertTrue(removed.saved)
        await until("at the signer") { Stub.waiting?.count == 2 }

        let page = RelayListSaver()
        var opened = false
        page.lookUp(done: { opened = true })
        await until("My Relays opens") { opened }
        XCTAssertEqual(page.draft?.published.read, [a, c], "it shows the Save on its way, not the list from before it")
        XCTAssertEqual(page.draft?.published.relayListKnown, true)
        page.draft = page.draft.map(add(d))
        page.save()
        XCTAssertEqual(Stub.said.count, 1)
        XCTAssertTrue(Stub.said[0].contains("your last save is still waiting for your signer"), Stub.said[0])
        XCTAssertEqual(Stub.signed.count, 1)

        // Signed, and on the relays: the same page can save now.
        Stub.published[owner] = published(read: [a, c], dms: [a], at: 1_000)
        Stub.answer(1_000)
        for _ in 0..<20 { await Task.yield() }
        page.save()
        await until("the second Save is signed") { Stub.signed.count == 2 }
        XCTAssertEqual(urls(Stub.signed[1].tags), [a, c, d], "b stays out")
        Stub.answer(1_001)
    }

    func testTwoAddsInARowKeepBoth() async {
        let first = await save(add(d))
        XCTAssertTrue(first.saved)
        await until("signed") { Stub.signed.count == 1 }
        // The relays still send the list from before the first Add.
        let e = "wss://e.example.com"
        let edit = await ready()
        XCTAssertEqual(edit.state?.published.read, [a, b, c, d])
        Stub.published[owner] = published(read: [a, b, c, d], dms: [a, b], at: 1_000)
        var saved = false
        edit.save(add(e)) { saved = true }
        await until("saved") { saved && Stub.signed.count == 2 }
        XCTAssertEqual(urls(Stub.signed[1].tags), [a, b, c, d, e])
    }

    func testASecondAddWhileTheFirstIsAtTheSignerSaysSo() async {
        Stub.waiting = []
        _ = await save(add(d))
        await until("at the signer") { Stub.waiting?.count == 1 }
        let again = await save(add("wss://e.example.com"))
        XCTAssertFalse(again.saved)
        XCTAssertTrue(again.edit.refused!.contains("still waiting for your signer"), again.edit.refused!)
        XCTAssertEqual(Stub.signed.count, 1)
        XCTAssertEqual(config.feedRelays, [a, b, c, d])
        Stub.answer(1_000)
    }

    /// A signer that said no: what is really out there counts again.
    func testAfterARefusedSignTheNextChangeStartsFromThePublishedList() async {
        Stub.waiting = []
        _ = await save(remove(b))
        await until("at the signer") { Stub.waiting?.count == 2 }
        Stub.answer(nil)
        await until("said so") { Stub.said.count == 2 }
        let edit = await ready()
        XCTAssertEqual(edit.state?.published.read, [a, b, c])
    }

    // MARK: Accounts

    func testASwitchInTheMiddleOfASaveSavesNothing() async {
        let edit = await ready()
        // The switch lands while Save reads the lists again.
        Stub.onLookup = { [self] in Stub.onLookup = nil; switchTo(second) }
        edit.save(remove(b)) { XCTFail("saved") }
        await until("refused") { edit.refused != nil }
        XCTAssertTrue(edit.refused!.hasPrefix("Not saved"), edit.refused!)
        XCTAssertEqual(ConfigService.shared.saves, 0)
        XCTAssertTrue(Stub.signed.isEmpty && Stub.signedInboxes.isEmpty)
        XCTAssertEqual(config.relayLists(for: owner).read, [a, b, c])
        XCTAssertEqual(config.relayLists(for: second).read, [d, a])
    }

    func testASwitchWhileTheSignerHasItLeavesTheOtherAccountFree() async {
        Stub.waiting = []
        _ = await save(remove(b))
        await until("at the signer") { Stub.waiting?.count == 2 }
        switchTo(second)
        let page = RelayListSaver()
        var opened = false
        page.lookUp(done: { opened = true })
        await until("opens") { opened }
        XCTAssertEqual(page.draft?.published.read, [d, a], "its own lists")
        // The late answer is the first account's, and counts for nothing here.
        Stub.answer(5_000)
        for _ in 0..<20 { await Task.yield() }
        page.draft = page.draft.map(add(c))
        page.save()
        await until("saved for the second account") { Stub.signed.count == 2 }
        XCTAssertEqual(Stub.signed[1].account, second)
        XCTAssertEqual(urls(Stub.signed[1].tags), [d, a, c])
        Stub.answer(5_001)
    }

    func testThereAndBackStartsANewRecordWithNoPageOpen() async {
        Stub.waiting = []
        _ = await save(add(d))
        await until("at the signer") { Stub.waiting?.count == 1 }
        switchTo(second)
        switchTo("")
        let edit = await ready()
        XCTAssertEqual(edit.state?.published.read, [a, b, c], "read from the relays, not from the Save before the switch")
        Stub.answer(1_000)
    }
}
