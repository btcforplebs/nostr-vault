import XCTest
@testable import MediaLogic

/// Each account has its own streaming switch and pays only for what it
/// listened to. The same cases run on Android (`ValueStreamAccountTest.kt`).
final class ValueStreamAccountTests: XCTestCase {
    private typealias L = ValueStreamLedger
    private let amy = String(repeating: "a", count: 64), ben = String(repeating: "b", count: 64)
    private let on = L.Settings(enabled: true, satsPerMinute: 10, capPerEpisode: 500, capPerDay: 100)
    private let host = L.Recipient(name: "Host", address: "host@ln.example", split: 1)

    // MARK: - The switch

    private func defaults(old: Bool?) throws -> UserDefaults {
        let name = "ValueStreamAccountTests." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        if let old {
            d.set(try JSONEncoder().encode(L.Settings(enabled: old)), forKey: ValueStreamSwitches.settingsKey)
        }
        return d
    }

    func testOnUpdateEveryAccountKeepsWhatTheOneSwitchSaid() throws {
        let wasOn = try defaults(old: true)
        ValueStreamSwitches.convertOnce(accounts: [amy, ben], defaults: wasOn)
        let on = try XCTUnwrap(ValueStreamSwitches.saved(wasOn))
        XCTAssertTrue(on.isOn(amy) && on.isOn(ben))
        for old in [false, nil] {
            let wasOff = try defaults(old: old)
            ValueStreamSwitches.convertOnce(accounts: [amy, ben], defaults: wasOff)
            XCTAssertEqual(ValueStreamSwitches.saved(wasOff), ValueStreamSwitches())
        }
    }

    /// Converted as the app starts, with the accounts there then. Every later start leaves it alone.
    func testAnAccountAddedAfterTheUpdateStartsOff() throws {
        let d = try defaults(old: true)
        ValueStreamSwitches.convertOnce(accounts: [amy], defaults: d)
        ValueStreamSwitches.convertOnce(accounts: [amy, ben], defaults: d)
        XCTAssertEqual(ValueStreamSwitches.saved(d)?.isOn(amy), true)
        XCTAssertEqual(ValueStreamSwitches.saved(d)?.isOn(ben), false)
    }

    func testSetUpAnewStartsOff() throws {
        let d = try defaults(old: true)
        XCTAssertNil(ValueStreamSwitches.saved(d), "not converted: nobody streams")
        ValueStreamSwitches.convertOnce(accounts: [], defaults: d)
        ValueStreamSwitches.convertOnce(accounts: [amy], defaults: d)
        XCTAssertEqual(ValueStreamSwitches.saved(d)?.isOn(amy), false)
    }

    /// The config is read, then the switch is converted, before anything can add an account.
    func testItIsConvertedAsTheConfigLoads() throws {
        let config = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/Services/ConfigService.swift"), encoding: .utf8)
        let start = try XCTUnwrap(config.range(of: "    init() {")), end = try XCTUnwrap(config.range(of: "    func reload() {"))
        XCTAssertTrue(config[start.upperBound..<end.lowerBound].contains("ValueStreamSwitches.convertOnce(accounts: allAccountHexes)"))
    }

    func testOneAccountsSwitchLeavesTheOthersAlone() {
        var s = ValueStreamSwitches(on: [amy: true, ben: true])
        s.set(false, account: amy.uppercased())
        XCTAssertFalse(s.isOn(amy))
        XCTAssertTrue(s.isOn(ben))
        s.set(true, account: "")
        XCTAssertFalse(s.isOn(""), "no account: never on")
    }

    /// Delete Account takes the entry out, so the account starts off if it comes back.
    func testARemovedAccountsSwitchIsForgotten() {
        let kept = AccountDataSweep.scrubbed([amy: true, ben: true], hex: amy, npub: "") as? [String: Bool]
        XCTAssertEqual(kept, [ben: true])
    }

    // MARK: - Who pays

    private func listened(_ l: inout L, _ account: String, minutes: Double, settings: L.Settings? = nil) {
        l.accrue(seconds: minutes * 60, settings: settings ?? on, recipients: [host], episode: "e", day: "d", now: 0, account: account)
    }

    func testAnAccountNeverPaysForWhatAnotherListenedTo() {
        var l = L()
        listened(&l, amy, minutes: 6)
        XCTAssertTrue(l.due(flush: true, minSat: [:], account: ben).isEmpty)
        listened(&l, ben, minutes: 3)
        let ben30 = l.due(flush: true, minSat: [:], account: ben)
        XCTAssertEqual(ben30.map(\.msat), [30_000])
        XCTAssertEqual(ben30.map { L.parts($0.address).address }, ["host@ln.example"])
        let amy60 = l.due(flush: true, minSat: [:], account: amy)
        XCTAssertEqual(amy60.map(\.msat), [60_000], "still owed by the one who listened")

        l.markInFlight(amy60[0].address, msat: 60_000)
        l.settled(amy60[0].address, msat: 60_000, feeSat: 0, episode: "e", day: "d")
        XCTAssertEqual(l.due(flush: true, minSat: [:], account: ben).map(\.msat), [30_000])
        XCTAssertTrue(l.due(flush: true, minSat: [:], account: amy).isEmpty)
    }

    func testTheLimitsHoldForAllAccountsTogether() {
        var l = L()
        listened(&l, amy, minutes: 6)
        listened(&l, ben, minutes: 9)
        XCTAssertEqual(l.room(settings: on, episode: "e", day: "d"), 100)
        for account in [ben, amy] {
            for d in l.due(flush: true, minSat: [:], account: account, room: l.room(settings: on, episode: "e", day: "d")) {
                l.markInFlight(d.address, msat: d.msat)
                l.settled(d.address, msat: d.msat, feeSat: 0, episode: "e", day: "d")
            }
        }
        XCTAssertEqual(l.paidPerDay["d"], 100, "90 by one and 10 by the other, not 150")
        XCTAssertEqual(l.due(flush: true, minSat: [:], account: amy).map(\.msat), [50_000], "the rest stays owed")
        XCTAssertTrue(l.capped(settings: on, episode: "e", day: "d", account: ben))
    }

    /// An account with an empty wallet owes for weeks. That mustn't stop another one's streaming.
    func testWhatOneAccountOwesDoesNotStopAnother() {
        var l = L()
        listened(&l, amy, minutes: 10)
        XCTAssertTrue(l.capped(settings: on, episode: "e", day: "d", account: amy))
        XCTAssertFalse(l.capped(settings: on, episode: "e", day: "d", account: ben))
    }

    func testWhatIsInFlightCountsForEveryone() {
        var l = L()
        listened(&l, amy, minutes: 10)
        l.markInFlight(L.key(amy, host.address), msat: 100_000)
        XCTAssertEqual(l.room(settings: on, episode: "e", day: "d"), 0)
        XCTAssertTrue(l.capped(settings: on, episode: "e", day: "d", account: ben))
    }

    // MARK: - On update

    func testWhatWasOwedBeforeGoesToTheAccountThatSentItElseTheOneInUse() throws {
        var l = L()
        listened(&l, "", minutes: 6)
        l.carry = [host.address: 0.5]
        var sent = l
        l.adopt(account: ben)
        XCTAssertEqual(l.due(flush: true, minSat: [:], account: ben).map(\.msat), [60_000])
        XCTAssertEqual(l.carry, [L.key(ben, host.address): 0.5])
        XCTAssertTrue(l.due(flush: true, minSat: [:], account: "").isEmpty)

        sent.markInFlight(host.address, msat: 60_000, sent: .init(episode: "e", day: "d", account: amy))
        sent.adopt(account: ben)
        XCTAssertEqual(sent.inFlight, [L.key(amy, host.address)])
        XCTAssertEqual(sent.sent?[L.key(amy, host.address)]?.account, amy)
        let again = sent
        sent.adopt(account: ben)
        XCTAssertEqual(sent, again, "only once")
    }
}
