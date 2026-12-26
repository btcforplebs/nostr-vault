import XCTest
@testable import MediaLogic

/// Boosts and streaming sats follow a song's own split. The cases are shared
/// with Android (`SongValueSplitTest.kt`), so both pay the same sats.
final class SongValueSplitTests: XCTestCase {
    private typealias L = ValueStreamLedger

    private struct Cases: Decodable {
        struct Case: Decodable {
            let name: String
            let tags: [[String]]
            let lud16: [String: String]
            let sats: Int64
            let boost: [String: Int64]
            let streamHour: [String: Double]
        }
        let author: String
        let cases: [Case]
    }

    private func cases() throws -> Cases {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "song-split-cases", withExtension: "json",
                                                  subdirectory: "Fixtures/SongSplit"))
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    func testBoostsPayTheSharedCases() throws {
        let all = try cases()
        XCTAssertGreaterThan(all.cases.count, 20)
        for c in all.cases {
            let people = ValueRecipients.forSong(tags: c.tags, author: all.author, lud16: c.lud16)
            let payments = BoostPlan.payments(sats: c.sats, recipients: people)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: payments.map { ($0.recipient.address, $0.sats) }), c.boost, c.name)
            for sats in [1, 7, 99, 100, 1_001, BoostPlan.maxSats] {
                XCTAssertLessThanOrEqual(BoostPlan.total(BoostPlan.payments(sats: sats, recipients: people)), sats, c.name)
            }
        }
    }

    func testStreamingPaysTheSharedCases() throws {
        let all = try cases()
        let settings = L.Settings(enabled: true, satsPerMinute: 10, capPerEpisode: 100_000, capPerDay: 100_000)
        for c in all.cases {
            let people = ValueRecipients.forSong(tags: c.tags, author: all.author, lud16: c.lud16)
            var l = L()
            for _ in 0..<7_200 {
                l.accrue(seconds: 0.5, settings: settings, recipients: people, episode: "s", day: "d", now: 0)
            }
            XCTAssertEqual(Set(l.owed.keys), Set(c.streamHour.keys), c.name)
            for (address, msat) in c.streamHour {
                XCTAssertEqual(Double(l.owed[address]?.msat ?? 0), msat, accuracy: 2, c.name)
            }
            XCTAssertLessThanOrEqual(l.owedTotal, 600_000, c.name)
        }
    }

    // MARK: - Who can't be paid

    private let bea = String(repeating: "b", count: 64), cal = String(repeating: "c", count: 64)
    private let author = String(repeating: "a", count: 64)

    func testSomeoneWithNoAddressIsSaidAndNotPaid() {
        let people = ValueRecipients.forSong(tags: [["zap", bea, "", "1"], ["zap", cal, "", "1"]], author: author,
                                             lud16: [bea: "bea@ln.example"], names: [bea: "Bea", cal: "Cal"])
        XCTAssertEqual(ValueRecipients.skippedLine(people),
                       "1 of 2 recipients can be paid; no lightning address found for Cal.")
        XCTAssertEqual(people.map(ValueRecipients.skippedReason), ["share under 1 sat", "no lightning address found"])
        XCTAssertEqual(BoostPlan.skipped(people, payments: BoostPlan.payments(sats: 100, recipients: people)).map(\.name), ["Cal"])
        let node = L.Recipient(name: "Node", address: "03abcdef", split: 1, type: "node")
        XCTAssertEqual(ValueRecipients.skippedReason(node), "needs keysend")
    }

    func testAnAddressThatLoadsLateIsPaidFromThenOn() {
        let tags = [["zap", bea, "", "1"], ["zap", cal, "", "1"]]
        let now = ValueRecipients.forSong(tags: tags, author: author, lud16: [bea: "bea@ln.example"])
        let later = ValueRecipients.forSong(tags: tags, author: author, lud16: [bea: "bea@ln.example", cal: "cal@ln.example"])
        XCTAssertEqual(ValueRecipients.updated(now, fresh: later), later)
        XCTAssertEqual(ValueRecipients.updated(later, fresh: now), later, "a profile that dropped out changes nothing")
    }

    // MARK: - Shows

    /// A show's own key is never paid, and a split never applies to a show.
    func testShowsKeepTheirOwnRule() throws {
        let show = String(repeating: "f", count: 64)
        XCTAssertTrue(ValueRecipients.forNostrShow(show: show, verifiedHosts: [show], lud16: [show: "show@ln.example"]).isEmpty)
        let service = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/Services/Audio/ValueStreamService.swift"), encoding: .utf8)
        let podcast = try XCTUnwrap(service.range(of: "if let podcast = track.podcast {"))
        let song = try XCTUnwrap(service.range(of: "ValueRecipients.forSong(tags:"))
        XCTAssertLessThan(podcast.lowerBound, song.lowerBound, "a show is answered before any split is read")
    }
}
