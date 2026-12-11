import XCTest
@testable import CashuWallet

/// The set-up mint list (A3, onboarding doc Option B): trust = people you
/// follow who recommend a mint (NIP-87), Suggested on the vetted few,
/// nothing pre-picked, Create needs a mint.
final class MintRecommendationsTests: XCTestCase {
    private func rec(_ author: String, _ urls: [String], k: String = "38172") -> MintRecommendations.Recommendation {
        .init(author: author, tags: [["k", k], ["d", "x"]] + urls.map { ["u", $0] })
    }

    func testNormalizeMatchesTheEngine() {
        XCTAssertEqual(MintRecommendations.normalize(" https://Mint.Example.com/Bitcoin/ "), "https://mint.example.com/Bitcoin")
        XCTAssertEqual(MintRecommendations.normalize("mint.example.com"), "https://mint.example.com")
        XCTAssertEqual(MintRecommendations.normalize("http://127.0.0.1:3338"), "http://127.0.0.1:3338")
        XCTAssertNil(MintRecommendations.normalize("http://mint.example.com"))
        XCTAssertNil(MintRecommendations.normalize("https://mint.example.com/?x=1"))
        XCTAssertNil(MintRecommendations.normalize("https://u:p@mint.example.com"))
        XCTAssertNil(MintRecommendations.normalize(""))
    }

    func testCountsOnlyFollowsAndCashuMintsOncePerPerson() {
        let recs = [
            rec("A", ["https://m1.example", "https://M1.example/"]), // same mint twice: once
            rec("a", ["https://m1.example"]),                        // same person again: once
            rec("b", ["https://m1.example", "https://m2.example"]),
            rec("stranger", ["https://m2.example"]),                 // not followed
            rec("b", ["https://m3.example"], k: "38173"),            // fedimint, not Cashu
        ]
        let counts = MintRecommendations.counts(recs, follows: ["a", "b"])
        XCTAssertEqual(counts, ["https://m1.example": 2, "https://m2.example": 1])
    }

    func testRowsRecommendedFirstThenSuggestedNothingTicked() {
        let rows = MintRecommendations.rows(counts: ["https://m2.example": 1, "https://m1.example": 3,
                                                     "https://mint.macadamia.cash": 2])
        XCTAssertEqual(rows.map(\.url), ["https://m1.example", "https://mint.macadamia.cash", "https://m2.example",
                                         "https://mint.minibits.cash/Bitcoin", "https://mint.cubabitcoin.org"])
        XCTAssertEqual(rows[1].suggested, true)
        XCTAssertEqual(rows[1].trustLine, "2 people you follow recommend it")
        XCTAssertEqual(rows[2].trustLine, "1 person you follow recommends it")
        XCTAssertNil(rows[3].trustLine)
        XCTAssertFalse(rows[0].suggested)
    }

    func testNoRecommendationsStillListsSuggested() {
        XCTAssertEqual(MintRecommendations.rows(counts: [:]).map(\.url), MintRecommendations.suggested)
        XCTAssertTrue(MintRecommendations.rows(counts: [:]).allSatisfy(\.suggested))
    }

    func testCreateNeedsAMint() {
        XCTAssertFalse(MintRecommendations.canCreate(chosen: []))
        XCTAssertTrue(MintRecommendations.canCreate(chosen: ["https://m1.example"]))
    }

    func testProbeReadsNameFromInfo() {
        let info = #"{"name":"Test","nuts":{"4":{"methods":null}}}"#
        XCTAssertEqual(CashuMintProbe.parseName(Data(info.utf8), url: "https://t.example"), "Test")
        XCTAssertEqual(CashuMintProbe.parseName(Data(#"{"name":"","nuts":{}}"#.utf8), url: "https://t.example"), "t.example")
        XCTAssertNil(CashuMintProbe.parseName(Data("<html>".utf8), url: "https://t.example"))
    }

    /// The engine's rule: an active keyset in sat. NUT-04/05 methods are
    /// not used (Coinos and the test mint send null there).
    func testProbeSatsFromKeysets() {
        let sat = #"{"keysets":[{"id":"00a","unit":"usd","active":true},{"id":"00b","unit":"sat","active":true}]}"#
        XCTAssertEqual(CashuMintProbe.hasSatKeyset(Data(sat.utf8)), true)
        let inactive = #"{"keysets":[{"id":"00b","unit":"sat","active":false},{"id":"00a","unit":"usd","active":true}]}"#
        XCTAssertEqual(CashuMintProbe.hasSatKeyset(Data(inactive.utf8)), false)
        XCTAssertNil(CashuMintProbe.hasSatKeyset(Data("{}".utf8)))
    }
}
