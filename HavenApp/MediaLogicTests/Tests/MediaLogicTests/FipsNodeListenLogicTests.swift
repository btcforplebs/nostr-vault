import XCTest
@testable import MediaLogic

/// FIPS Node `listen` on NV's mesh port (FipsNodeListenLogic, §5.4 PR 2).
final class FipsNodeListenLogicTests: XCTestCase {
    func testRequestsCarryPort80AndTheAppName() throws {
        for (req, op) in [(FipsNodeListenLogic.listenRequest(), "listen"), (FipsNodeListenLogic.unlistenRequest(), "unlisten")] {
            let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(req.utf8)) as? [String: Any])
            XCTAssertEqual(o["v"] as? Int, 1)
            XCTAssertEqual(o["op"] as? String, op)
            XCTAssertEqual(o["port"] as? Int, 80)
            XCTAssertEqual(o["app"] as? String, "Nostr Vault")
            XCTAssertLessThanOrEqual(req.utf8.count, 512, "one datagram")
        }
    }

    /// Only while FIPS Node carries the mesh and this phone serves: a plain
    /// reading iPhone answers no strangers.
    func testWantsOnlyWhileServingOnFipsNode() {
        XCTAssertTrue(FipsNodeListenLogic.wants(fdPortOpen: true, ownerKiosk: true, sharesWhileOpen: false))
        XCTAssertTrue(FipsNodeListenLogic.wants(fdPortOpen: true, ownerKiosk: false, sharesWhileOpen: true))
        XCTAssertFalse(FipsNodeListenLogic.wants(fdPortOpen: true, ownerKiosk: false, sharesWhileOpen: false), "plain reading phone")
        XCTAssertFalse(FipsNodeListenLogic.wants(fdPortOpen: false, ownerKiosk: true, sharesWhileOpen: true), "engine path")
    }

    func testReplies() {
        func d(_ s: String) -> Data { Data(s.utf8) }
        XCTAssertEqual(FipsNodeListenLogic.reply(d(#"{"v":1,"op":"listen","ok":"listening","port":80}"#)), .listening)
        XCTAssertEqual(FipsNodeListenLogic.reply(d(#"{"v":1,"op":"unlisten","ok":"unlistened","port":80}"#)), .unlistened)
        // An older FIPS Node (range 1024-16383 only).
        XCTAssertEqual(FipsNodeListenLogic.reply(d(#"{"v":1,"op":"listen","error":"permission_denied","message":"port 80 is outside the listen range 1024-16383"}"#)),
                       .refused("permission_denied"))
        XCTAssertEqual(FipsNodeListenLogic.reply(nil), .none, "no reply")
        XCTAssertEqual(FipsNodeListenLogic.reply(d(#"{"v":1,"op":"listen","ok":"listening","port":8080}"#)), .none, "another port")
        XCTAssertEqual(FipsNodeListenLogic.reply(d(#"{"v":1,"op":"status","running":true}"#)), .none)
        XCTAssertEqual(FipsNodeListenLogic.reply(d("junk")), .none)
    }

    func testUptimeAndRestart() {
        let st = Data(#"{"v":1,"op":"status","ok":"status","running":true,"uptime_s":93}"#.utf8)
        XCTAssertEqual(FipsNodeListenLogic.uptime(fromStatusReply: st), 93)
        XCTAssertNil(FipsNodeListenLogic.uptime(fromStatusReply: Data(#"{"v":1,"op":"status","running":false}"#.utf8)))
        XCTAssertNil(FipsNodeListenLogic.uptime(fromStatusReply: nil))
        XCTAssertTrue(FipsNodeListenLogic.restarted(last: 300, now: 4))
        XCTAssertFalse(FipsNodeListenLogic.restarted(last: 300, now: 330))
        XCTAssertFalse(FipsNodeListenLogic.restarted(last: nil, now: 4), "first look")
        XCTAssertFalse(FipsNodeListenLogic.restarted(last: 300, now: nil), "no answer is not a restart")
    }

    /// A held listen is sent again on every look (a restart the uptime
    /// missed is covered); a refusal that stands (older FIPS Node) is not
    /// asked again until a restart: no retry storm.
    func testSteps() {
        typealias L = FipsNodeListenLogic
        XCTAssertEqual(L.step(wants: true, held: .none, restarted: false), .listen)
        XCTAssertEqual(L.step(wants: true, held: .listening, restarted: false), .listen, "every look")
        XCTAssertEqual(L.step(wants: true, held: .listening, restarted: true), .listen)
        XCTAssertEqual(L.step(wants: true, held: .refused("permission_denied"), restarted: false), .none)
        XCTAssertEqual(L.step(wants: true, held: .refused("permission_denied"), restarted: true), .listen)
        XCTAssertEqual(L.step(wants: false, held: .listening, restarted: false), .unlisten)
        XCTAssertEqual(L.step(wants: false, held: .none, restarted: true), .none)
        XCTAssertEqual(L.step(wants: false, held: .refused("permission_denied"), restarted: false), .none)
    }

    /// Only a refusal that cannot clear by itself is kept until a restart.
    func testRefusalsThatStand() {
        XCTAssertTrue(FipsNodeListenLogic.refusalStands("permission_denied"))
        XCTAssertTrue(FipsNodeListenLogic.refusalStands("invalid_input"))
        for error in ["not_connected", "out_of_memory", "addr_in_use", "something_new"] {
            XCTAssertFalse(FipsNodeListenLogic.refusalStands(error), error)
        }
    }

    /// The door's total follows what is left of today, so the door and the
    /// kiosk engine together never move more than the daily budget.
    func testDoorTotalFollowsTheBudget() {
        XCTAssertEqual(FipsNodeListenLogic.doorTotal(moved: 300, remaining: 700), 1000)
        XCTAssertEqual(FipsNodeListenLogic.doorTotal(moved: 300, remaining: 0), 300, "spent: no more for the door")
        XCTAssertEqual(FipsNodeListenLogic.doorTotal(moved: 0, remaining: 0), 0)
        // The engine spends 400 between charges: the door's room shrinks by it.
        var b = KioskDailyBudget(day: KioskDailyBudget.dayKey(Date()))
        b.add(KioskDailyBudget.daily - 1000, now: Date())
        let before = FipsNodeListenLogic.doorTotal(moved: 100, remaining: b.remaining)
        b.record(engineTx: 400, now: Date())
        XCTAssertEqual(FipsNodeListenLogic.doorTotal(moved: 100, remaining: b.remaining), before - 400)
    }

    func testDoorBytesAndBudget() {
        XCTAssertEqual(FipsNodeListenLogic.newBytes(moved: 500, last: 200), 300)
        XCTAssertEqual(FipsNodeListenLogic.newBytes(moved: 50, last: 200), 50, "new door session")
        var b = KioskDailyBudget(day: KioskDailyBudget.dayKey(Date()))
        b.add(1000, now: Date())
        b.add(-5, now: Date())
        XCTAssertEqual(b.usedBytes, 1000)
        b.add(KioskDailyBudget.daily, now: Date())
        XCTAssertTrue(b.spent)
    }
}
