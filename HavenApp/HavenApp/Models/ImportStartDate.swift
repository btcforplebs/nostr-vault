import Foundation

/// The import's start day, saved as "2023-01-01" and picked in a date picker.
/// The picker shows and returns days in the device's own time zone, so both
/// ways go through that one: read as UTC, the day showed as the one before
/// everywhere west of Greenwich. Noon, so no clock change can move the day,
/// and always the Gregorian calendar, whatever the device uses.
enum ImportStartDate {
    static func date(from text: String, timeZone: TimeZone = .current) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return nil }
        let calendar = calendar(timeZone)
        let wanted = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: wanted),
              calendar.dateComponents([.year, .month, .day], from: date)
                == DateComponents(year: year, month: month, day: day) else { return nil }
        return date
    }

    static func text(from date: Date, timeZone: TimeZone = .current) -> String {
        let day = calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 1, day.day ?? 1)
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
