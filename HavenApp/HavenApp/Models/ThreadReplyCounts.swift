import Foundation

/// How many replies each note has in a thread's pool, counted once per
/// reply list rather than once per condensed line (each line used to scan
/// the whole pool: O(n²) per redraw).
enum ThreadReplyCounts {
    static func byParent<T>(_ pool: [T], parentId: (T) -> String?) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in pool {
            if let parent = parentId(item) { counts[parent, default: 0] += 1 }
        }
        return counts
    }
}
