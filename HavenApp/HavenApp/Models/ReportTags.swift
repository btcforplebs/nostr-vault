import Foundation

/// The tags of a NIP-56 report (kind 1984). The report type goes as the 3rd
/// entry of the tag naming what is reported: `["e", id, "spam"]` for a note
/// (its author in a plain `["p", pubkey]`), `["p", pubkey, "spam"]` for a
/// person. No separate `reason` tag: readers look for the type on e/p.
/// Twins: Android ReportTags.kt, web net/reports.js reportTemplate.
enum ReportTags {
    /// NIP-56's report types.
    static let types: Set<String> = ["nudity", "malware", "profanity", "illegal", "spam", "impersonation", "other"]

    /// The NIP-56 type for a reason the report dialog offers. NIP-56 has no
    /// "violence", so that one (and anything unknown) goes out as "other".
    static func type(for reason: String) -> String {
        let r = reason.trimmingCharacters(in: .whitespaces).lowercased()
        return types.contains(r) ? r : "other"
    }

    /// Reporting a note by `pubkey`.
    static func event(id: String, pubkey: String, reason: String) -> [[String]] {
        [["e", id, type(for: reason)], ["p", pubkey]]
    }

    /// Reporting a person.
    static func user(pubkey: String, reason: String) -> [[String]] {
        [["p", pubkey, type(for: reason)]]
    }
}
