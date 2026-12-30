import XCTest
@testable import MediaLogic

/// After a factory reset no setting holds an account that was here, in its
/// name or in what it says, and streaming is off for whoever signs in next.
final class FactoryResetSettingsTests: XCTestCase {
    private let main = String(repeating: "a1", count: 32), second = String(repeating: "b2", count: 32)
    private let stranger = String(repeating: "c3", count: 32)

    private func empty() throws -> (UserDefaults, String) {
        let suite = "factory-reset-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, suite)
    }

    func testNoSettingHoldsEitherAccountInItsNameOrContents() throws {
        let (d, suite) = try empty()
        var switches = ValueStreamSwitches()
        var ledger = ValueStreamLedger()
        let host = ValueStreamLedger.Recipient(name: "Host", address: "host@ln.example", split: 1)
        for account in [main, second] {
            switches.set(true, account: account)
            ledger.accrue(seconds: 60, settings: .init(enabled: true), recipients: [host], episode: "e", day: "d", now: 0, account: account)
            d.set(1, forKey: "followersSeenAt.\(account)")
            d.set(1, forKey: "seen.\(MeshPairing.npub(hex: account))")
        }
        switches.save(d)
        d.set(try JSONEncoder().encode(ledger), forKey: "valueStream.ledger")
        d.set([main: ["id1"], second: ["id2"]], forKey: "accountUnreadIds")
        d.set(["\(second)|zap@ln.example"], forKey: "nv.nwcLud16Dismissed")
        d.set(["\(main.uppercased())|30023:x:y": "key"], forKey: "gatedArticle.keys.v1")
        d.set(["10063:x": "1:\(second)"], forKey: "serverListStamps.v2")
        d.set(["cats", MeshPairing.npub(hex: second)], forKey: "recentSearches")
        d.set(["wss://relay.example/\(MeshPairing.npub(hex: main))"], forKey: "searchRelays")
        d.set([["deep": [main]]], forKey: "nested")
        let kept: [String: Any] = ["useDarkMode": true, "feed.size": 3, "words": ["cats"], "someone.else": stranger]
        for (name, value) in kept { d.set(value, forKey: name) }
        XCTAssertGreaterThan(ledger.owedTotal, 0)

        AccountDataSweep.removeSettings(holding: ["", "ab"], from: d)
        XCTAssertEqual(d.persistentDomain(forName: suite)?.count, 17, "no key, nothing removed")
        AccountDataSweep.removeSettings(holding: [main, second], from: d)
        XCTAssertEqual(d.persistentDomain(forName: suite)?.keys.sorted(), kept.keys.sorted())
        XCTAssertEqual(ValueStreamSwitches.saved(d)?.isOn(main), false)
    }

    /// With the switches gone and the old device setting still on, the next start turned everyone's on.
    func testStreamingIsOffForTheSameKeyAfterAReset() throws {
        let (d, _) = try empty()
        d.set(try JSONEncoder().encode(ValueStreamLedger.Settings(enabled: true)), forKey: ValueStreamSwitches.settingsKey)
        ValueStreamSwitches.convertOnce(accounts: [main, second], defaults: d)
        XCTAssertEqual(ValueStreamSwitches.saved(d)?.isOn(main), true)
        ValueStreamSwitches.forgetAll(d)
        ValueStreamSwitches.convertOnce(accounts: [main], defaults: d)
        XCTAssertEqual(ValueStreamSwitches.saved(d), ValueStreamSwitches())
    }

    @MainActor
    func testUnclearPaymentsAreForgotten() async throws {
        let (d, _) = try empty()
        let payments = PendingPayments(defaults: d)
        let key = ZapPendingGuard.key(noteId: "", address: nil, pubkey: second)
        let claimed = await payments.claim(key) { true }
        let id = try XCTUnwrap(claimed)
        payments.paying(key, id)
        XCTAssertTrue(PendingPayments(defaults: d).isPending(key))
        payments.forgetForReset()
        XCTAssertNil(d.object(forKey: "payments.unclear"))
        payments.end(key, id)
        XCTAssertFalse(PendingPayments(defaults: d).isPending(key))
    }

    // MARK: Memory

    /// Memory is emptied before the settings are swept: these save again by themselves.
    func testWhatIsHeldInMemoryGoesBeforeTheSweep() throws {
        let reset = try AppSource.part(of: "Services/ConfigService.swift", from: "func resetApp()", to: "func quitApp()")
        let leftovers = try XCTUnwrap(reset.range(of: "ResetLeftovers.clear()"))
        let sweep = try XCTUnwrap(reset.range(of: "AppDataWipe.sweepCaches("))
        XCTAssertLessThan(leftovers.lowerBound, sweep.lowerBound)
        XCTAssertTrue(try AppSource.read("Services/ResetLeftovers.swift").contains("ResetMemory.clear()"))
        let memory = try AppSource.read("Services/ResetMemory.swift")
        for store in ["ValueStreamService", "PendingPayments", "AudioResumeStore", "AccountUnreadStore", "GroupSeenStore",
                      "GroupMuteStore", "RelayFeedVisit", "GroupsFeedStore", "RelaysFeedStore", "RelayPageStore",
                      "MessagesRelays", "MuteListStore",
                      "DroppedPostsStore", "EmojiPaletteStore", "HomeVaultSender", "DesktopVaultStatusStore"] {
            XCTAssertTrue(memory.contains("\(store).shared.forgetForReset()"), store)
        }
        for call in ["MusicFeedState.shared.clearRecentArtists()", "MediaCacheService.shared.forgetNotFoundForReset()",
                     "BrowserRelaySender.shared.setRelay(nil)"] {
            XCTAssertTrue(memory.contains(call), call)
        }
        // The player saves its place as it stops.
        XCTAssertLessThan(try XCTUnwrap(memory.range(of: "MusicPlayerService.shared.stop()")).lowerBound,
                          try XCTUnwrap(memory.range(of: "AudioResumeStore.shared.forgetForReset()")).lowerBound)
    }

    /// A settle already out stops at its next step, the last one just before the wallet pays.
    func testASettleStartedBeforeTheResetPaysNothing() throws {
        let service = try AppSource.read("Services/Audio/ValueStreamService.swift")
        XCTAssertEqual(service.components(separatedBy: "guard turn == self.turn else { return }").count - 1, 2)
        XCTAssertTrue(service.contains("guard turn == self.turn else { throw CancellationError() }"))
        XCTAssertTrue(try AppSource.read("Services/Cashu/CashuWalletService.swift").contains("try await willMelt?(quote)"))
    }
}
