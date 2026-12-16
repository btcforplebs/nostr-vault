import Foundation

/// Hands a buffer's contents to the caller and leaves an empty array behind.
///
/// `removeAll(keepingCapacity: true)` on a buffer whose storage was just
/// copied into a snapshot cannot clear in place: Swift allocates a fresh
/// buffer at the old capacity. After one big return burst every feed flush
/// malloc'd burst-sized buffers again, the logged 3.5 crash "allocation
/// failure in BackgroundAccumulator.drain" (RESEARCH NV_CRASH_AUDIT_FEED
/// 2026-12-16 #1). Taking the array allocates nothing.
enum BufferTake {
    static func take<T>(_ buffer: inout [T]) -> [T] {
        let out = buffer
        buffer = []
        return out
    }
}
