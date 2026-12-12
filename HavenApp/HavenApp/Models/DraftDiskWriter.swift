import Foundation

/// Writes the drafts file off the main thread, one write at a time and in
/// the order asked, so an older snapshot can never land after a newer one.
/// The typing autosave used to encode and write the whole drafts file on
/// main every pause (Tidy 2026-12-11, nv-bugperf a595f3e0); only the save
/// before a post still waits for the disk.
final class DraftDiskWriter: @unchecked Sendable {
    private let queue: DispatchQueue

    init(label: String = "nv.drafts.disk") {
        queue = DispatchQueue(label: label, qos: .utility)
    }

    /// `durable`: return only once `data()` is on disk (and every write
    /// asked for before it). Otherwise the caller goes on at once.
    func write(to url: URL, durable: Bool, data: @escaping @Sendable () -> Data?) {
        let work: @Sendable () -> Void = {
            guard let bytes = data() else { return }
            try? bytes.write(to: url, options: .atomic)
        }
        if durable {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    /// Waits for every write asked for so far. Tests use it.
    func drain() {
        queue.sync {}
    }
}
