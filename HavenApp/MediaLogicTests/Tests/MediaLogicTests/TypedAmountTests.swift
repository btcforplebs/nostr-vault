import XCTest
@testable import MediaLogic

/// Hidden bug hunt, Settings 21: a custom zap in Arabic digits, 0 or 20 digits
/// sent the preset amount instead of what was typed.
final class TypedAmountTests: XCTestCase {
    private func sats(_ text: String) -> Int? { TypedAmount.sats(text, max: 10_000_000) }

    func testEveryKindOfDigitIsRead() {
        XCTAssertEqual(sats("500"), 500)
        XCTAssertEqual(sats("\u{0665}\u{0660}\u{0660}"), 500, "Arabic")
        XCTAssertEqual(sats("\u{06F5}\u{06F0}\u{06F0}"), 500, "Persian")
        XCTAssertEqual(sats("\u{096B}\u{0966}\u{0966}"), 500, "Hindi")
        XCTAssertEqual(sats(" 500 "), 500)
    }

    func testGroupsOfThreeInAnyFormat() {
        for text in ["1,000", "1.000", "1 000", "1\u{202F}000", "1'000", "1\u{2019}000", "\u{0661}\u{066C}\u{0660}\u{0660}\u{0660}"] {
            XCTAssertEqual(sats(text), 1_000, text)
        }
        XCTAssertEqual(sats("1,00,000"), 100_000)
        XCTAssertEqual(sats("1.250.000"), 1_250_000)
    }

    func testWhatCantBeReadForSureIsNoAmount() {
        for text in ["", " ", "0", "0.000", "1.5", "1,50", "1,000.50", "1,0000", "12,34", ",500", "500,", "-5", "1e3", "5\u{00BD}",
                     "\u{4E94}", "five", "10000001", String(repeating: "9", count: 20)] {
            XCTAssertNil(sats(text), text)
        }
    }

    /// Every sheet that takes a typed amount uses it, so an unreadable one turns Send off.
    func testTheSheetsUseIt() throws {
        for path in ["Views/Components/CustomZapSheet.swift", "Views/Audio/BoostSheet.swift", "Views/Audio/SongSplitZapSheet.swift"] {
            let text = try String(contentsOf: ZapPendingTests.appFile(path), encoding: .utf8)
            XCTAssertNotNil(text.range(of: #"TypedAmount\.sats\([^\n]*\?\? 0"#, options: .regularExpression), path)
        }
    }
}
