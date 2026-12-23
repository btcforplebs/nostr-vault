import CryptoKit
import Foundation

/// The shapes (width / height) of pictures and clips seen before, as saved on
/// disk. Only the newest `maxEntries` are kept. A link is stored as a short
/// hash, so the file doesn't list what was looked at.
struct SavedMediaShapes: Codable, Equatable {
    static let maxEntries = 5000

    struct Entry: Codable, Equatable {
        var ratio: Double
        /// Unix seconds it was last drawn (used only to drop the oldest).
        var at: Double
    }

    private(set) var entries: [String: Entry] = [:]

    static func key(for url: URL) -> String {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8))
        return String(hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, radix: 16)
    }

    /// From a very long screenshot to a wide banner. A shape outside this is
    /// treated as unknown: a post saying `100000x1` made a box with no height,
    /// and the picture in it was never seen.
    static let shapes: ClosedRange<Double> = 0.05...10

    static func isShape(_ ratio: Double) -> Bool { shapes.contains(ratio) }

    func ratio(for url: URL) -> Double? {
        entries.isEmpty ? nil : entries[Self.key(for: url)]?.ratio
    }

    mutating func store(_ ratio: Double, for url: URL, now: Date = Date()) {
        guard Self.isShape(ratio) else { return }
        entries[Self.key(for: url)] = Entry(ratio: ratio, at: now.timeIntervalSince1970)
    }

    /// Both lists; where both know a picture, the newer answer.
    func merging(_ other: SavedMediaShapes) -> SavedMediaShapes {
        var merged = self
        merged.entries.merge(other.entries) { $0.at >= $1.at ? $0 : $1 }
        return merged
    }

    /// Keeps the newest `limit`, without anything that isn't a shape.
    func pruned(to limit: Int = maxEntries) -> SavedMediaShapes {
        var kept = self
        kept.entries = entries.filter { Self.isShape($0.value.ratio) }
        guard kept.entries.count > limit else { return kept }
        let newest = kept.entries.sorted { $0.value.at > $1.value.at }.prefix(limit)
        kept.entries = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        return kept
    }
}

/// Reads and writes the saved shapes off the main thread, one at a time.
/// A missing, damaged or oversized file reads as nothing known.
actor MediaShapeStore {
    /// Far above what `maxEntries` takes; anything bigger isn't our file.
    static let maxFileBytes = 2_000_000

    private let file: URL

    init(file: URL) { self.file = file }

    /// In the app's own caches folder, which Delete Account empties.
    static var defaultFile: URL? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("media_shapes.json")
    }

    func load() -> SavedMediaShapes {
        guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= Self.maxFileBytes,
              let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(SavedMediaShapes.self, from: data) else { return SavedMediaShapes() }
        return saved.pruned()
    }

    func remove() { try? FileManager.default.removeItem(at: file) }

    func save(_ shapes: SavedMediaShapes) {
        guard let data = try? JSONEncoder().encode(shapes.pruned()) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
