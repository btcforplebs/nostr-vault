import XCTest
@testable import MediaLogic

/// Import Start Date shows and saves the day that was picked, wherever the
/// device is.
final class ImportStartDateTests: XCTestCase {
    private let zones = ["America/New_York", "America/Los_Angeles", "UTC", "Europe/Madrid", "Asia/Tokyo",
                         "Pacific/Kiritimati", "Pacific/Pago_Pago",
                         // Clocks that went forward at midnight: that day has no 00:00.
                         "America/Sao_Paulo", "Asia/Beirut", "America/Havana"]
        .compactMap(TimeZone.init(identifier:))

    /// What a date picker in `zone` shows for `date`.
    private func shown(_ date: Date, in zone: TimeZone) -> [Int?] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return [day.year, day.month, day.day]
    }

    func testTheSavedDayIsTheDayShown() throws {
        XCTAssertEqual(zones.count, 10)
        for zone in zones {
            for (text, day) in [("2023-01-01", [2023, 1, 1]), ("2018-11-04", [2018, 11, 4]),
                                ("2022-03-27", [2022, 3, 27]), ("2024-02-29", [2024, 2, 29])] {
                let date = try XCTUnwrap(ImportStartDate.date(from: text, timeZone: zone), "\(zone) \(text)")
                XCTAssertEqual(shown(date, in: zone), day, "\(zone)")
                XCTAssertEqual(ImportStartDate.text(from: date, timeZone: zone), text, "\(zone)")
            }
        }
    }

    /// The picker returns any time of the picked day.
    func testAnyTimeOfTheDaySavesThatDay() throws {
        for zone in zones {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            for hour in [3, 12, 23] {
                let picked = try XCTUnwrap(calendar.date(from: DateComponents(year: 2023, month: 12, day: 31, hour: hour)))
                XCTAssertEqual(ImportStartDate.text(from: picked, timeZone: zone), "2023-12-31", "\(zone) \(hour)")
            }
        }
    }

    func testTextThatIsNoDay() {
        for text in ["", "2023", "2023-13-01", "2023-02-30", "2023-01-01-01", "soon"] {
            XCTAssertNil(ImportStartDate.date(from: text), text)
        }
    }
}
