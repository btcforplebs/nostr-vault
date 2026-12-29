import XCTest
@testable import MediaLogic

final class ListingDraftTests: XCTestCase {
    private func draft(category: MarketCategory = .art, price: String = "21,000", currency: String = "SATS") -> ListingDraft {
        ListingDraft(title: "  Sunset print ", summary: "A3 giclée", description: "Signed.\n",
                     price: price, currency: currency, category: category, location: "Ohio",
                     imageURLs: [URL(string: "https://blossom.example/a.jpg")!, URL(string: "https://blossom.example/b.jpg")!])
    }

    func testTagsMatchNIP99() {
        let tags = draft().tags(publishedAt: 1_790_000_000, newDTag: { "d1" })
        XCTAssertEqual(tags, [
            ["d", "d1"], ["title", "Sunset print"], ["summary", "A3 giclée"],
            ["published_at", "1790000000"], ["price", "21000", "SATS"], ["location", "Ohio"],
            ["image", "https://blossom.example/a.jpg"], ["image", "https://blossom.example/b.jpg"],
            ["t", "Art"], ["status", "active"],
        ])
        XCTAssertEqual(draft().content(), "Signed.")
    }

    /// A listing we publish reads back through the grid's parser unchanged,
    /// in every category: the t tag alone has to land it in the same place.
    func testEveryCategoryRoundTrips() throws {
        for category in MarketCategory.allCases {
            var d = draft(category: category)
            d.title = "Item"; d.summary = ""; d.description = ""
            let listing = try XCTUnwrap(MarketListing(id: "x", pubkey: "pk", kind: 30402, content: d.content(),
                                                      createdAt: Date(), tags: d.tags(publishedAt: 0)))
            XCTAssertEqual(listing.category, category, "\(category)")
            XCTAssertEqual(listing.title, "Item")
            XCTAssertEqual(listing.images.count, 2)
            XCTAssertEqual(listing.price, "21000")
        }
    }

    func testIncompleteDrafts() {
        XCTAssertTrue(draft().isComplete)
        XCTAssertFalse(draft(price: "").isComplete)
        XCTAssertFalse(draft(price: "free").isComplete)
        XCTAssertFalse(draft(price: "-5").isComplete)
        var noPhoto = draft(); noPhoto.imageURLs = []
        XCTAssertFalse(noPhoto.isComplete)
        var noTitle = draft(); noTitle.title = "  "
        XCTAssertFalse(noTitle.isComplete)
        XCTAssertEqual(draft(price: "45.50", currency: "USD").normalizedPrice, "45.50")
    }

    func testEditKeepsAddress() {
        var d = draft(); d.dTag = "keep-me"
        XCTAssertEqual(d.tags(publishedAt: 0).first, ["d", "keep-me"])
    }

    // Hidden bug hunt, pages 8: "45,00" was listed as 4500 and "1.250,00" as 1.25.

    private func price(_ text: String, _ mark: String, currency: String = "EUR") -> String? {
        var d = draft(price: text, currency: currency)
        d.decimalMark = mark
        return d.normalizedPrice
    }

    func testAPriceMeansTheSameInEveryRegion() {
        for mark in [".", ","] {
            XCTAssertEqual(price("45,00", mark), "45.00")
            XCTAssertEqual(price("45.00", mark), "45.00")
            XCTAssertEqual(price("45,5", mark), "45.5")
            XCTAssertEqual(price("1.250,00", mark), "1250.00")
            XCTAssertEqual(price("1,250.00", mark), "1250.00")
            XCTAssertEqual(price("1 250,50", mark), "1250.50")
            XCTAssertEqual(price("1.250.000", mark), "1250000")
            XCTAssertEqual(price("1250", mark), "1250")
            XCTAssertEqual(price("0,99", mark), "0.99")
            XCTAssertEqual(price("\u{0664}\u{0665}\u{066B}\u{0665}", mark), "45.5", "Arabic digits and mark")
        }
    }

    /// One mark with three digits after it: a group mark where the region uses it as one.
    /// Where it is the region's decimal mark it could be 1250 or 1.25, so it isn't listed.
    func testAnUnclearPriceIsNotListed() {
        XCTAssertEqual(price("1,250", "."), "1250")
        XCTAssertEqual(price("1.250", ","), "1250")
        XCTAssertNil(price("1.250", "."))
        XCTAssertNil(price("1,250", ","))
        for text in ["1,25,0", "1.2.3", "1,2.3,4", "1e5", "inf", "nan", "-5", ".", "12 34,5"] {
            XCTAssertNil(price(text, "."), text)
        }
    }

    func testSatsAreWhole() {
        XCTAssertEqual(price("21.000", ".", currency: "SATS"), "21000")
        XCTAssertEqual(price("21,000", ",", currency: "SATS"), "21000")
        XCTAssertEqual(price("0", ".", currency: "SATS"), "0")
        XCTAssertNil(price("45,50", ",", currency: "SATS"))
    }

    func testTheFormSaysWhatWillBeListed() {
        XCTAssertNil(draft(price: "", currency: "EUR").priceNote)
        XCTAssertNil(draft(price: "45.50", currency: "EUR").priceNote)
        XCTAssertEqual(draft(price: "45,50", currency: "EUR").priceNote, "Listed as 45.50 EUR.")
        XCTAssertEqual(draft(price: "free", currency: "EUR").priceNote, "Can't tell what price this is. Type it like 1250 or 45.50.")
    }

    func testOnlyAFilledInFormAsksBeforeClosing() {
        let blank = ListingDraft(title: " ", summary: "", description: "\n", price: "", currency: "SATS",
                                 category: .other, location: "", imageURLs: [])
        XCTAssertFalse(blank.hasInput)
        for change: (inout ListingDraft) -> Void in [
            { $0.title = "Lamp" }, { $0.price = "5" }, { $0.location = "Ohio" }, { $0.category = .art }, { $0.currency = "USD" },
            { $0.imageURLs = [URL(string: "https://pending.invalid")!] },
        ] {
            var filled = blank
            change(&filled)
            XCTAssertTrue(filled.hasInput, "\(filled)")
        }
    }
}
