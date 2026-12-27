import XCTest
@testable import MediaLogic

/// "Check well-known relays for messages" shows what the engine says, never a guess.
@MainActor
final class WellKnownRelaysSettingTests: XCTestCase {
    /// Stands in for the engine's file.
    private final class Engine: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false, readyAfter: Int, saves: Bool
        init(readyAfter: Int = 0, saves: Bool = true) { self.readyAfter = readyAfter; self.saves = saves }
        func read() -> WellKnownRelaysSetting.State? {
            lock.lock(); defer { lock.unlock() }
            defer { readyAfter -= 1 }
            return .init(on: on, ready: readyAfter <= 0, relays: ["wss://relay.primal.net"])
        }
        func set(_ value: Bool) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if saves { on = value }
            return saves
        }
    }

    private func setting(_ engine: Engine) -> WellKnownRelaysSetting {
        WellKnownRelaysSetting(read: { engine.read() }, set: { engine.set($0) }, retry: 1_000_000)
    }

    func testReadsTheEnginesAnswer() {
        XCTAssertEqual(WellKnownRelaysSetting.State.parse(#"{"on":true,"ready":true,"relays":["wss://a"],"new":1}"#),
                       .init(on: true, ready: true, relays: ["wss://a"]))
        XCTAssertNil(WellKnownRelaysSetting.State.parse("no"))
        XCTAssertNil(WellKnownRelaysSetting.State.parse(nil))
    }

    func testNothingIsShownUntilTheEngineIsReady() async {
        let engine = Engine(readyAfter: 3), setting = setting(engine)
        XCTAssertNil(setting.state)
        await setting.change(true)
        XCTAssertFalse(engine.read()!.on, "no switch, no change")
        await setting.follow()
        XCTAssertEqual(setting.state?.on, false)
        XCTAssertEqual(setting.state?.relays, ["wss://relay.primal.net"])
    }

    func testOnAndOff() async {
        let setting = setting(Engine())
        await setting.follow()
        await setting.change(true)
        XCTAssertEqual(setting.state?.on, true)
        await setting.change(false)
        XCTAssertEqual(setting.state?.on, false)
        XCTAssertFalse(setting.notSaved)
        XCTAssertFalse(setting.saving)
    }

    func testAChangeThatIsNotSavedSaysSoAndShowsTheRealState() async {
        let setting = setting(Engine(saves: false))
        await setting.follow()
        await setting.change(true)
        XCTAssertEqual(setting.state?.on, false)
        XCTAssertTrue(setting.notSaved)
    }
}
