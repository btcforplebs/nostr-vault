import Foundation

/// Drops items whose id is already shown (or about to be), and repeats
/// within the batch itself. Two copies of one id in a lazy `ForEach` are
/// undefined in SwiftUI (RESEARCH NV_CRASH_AUDIT_FEED 2026-12-16 #3).
enum FeedIdDedupe {
    static func fresh<T>(_ batch: [T], id: (T) -> String, excluding have: Set<String>) -> [T] {
        var have = have
        return batch.filter { have.insert(id($0)).inserted }
    }
}
