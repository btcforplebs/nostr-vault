import Foundation
import CoreGraphics
import ImageIO

/// Masonry maths for the Vault's Media tab.
///
/// Each photo or video keeps its own shape: fixed-width columns, each tile
/// placed in whichever column is shortest so far, and each tile's height
/// worked out from the media's known size before any pixels load. A tile
/// whose size is not known is square. Because every height is known up
/// front, the grid never re-measures a tile when its image arrives.
///
/// Kept free of SwiftUI so it can be tested directly; the view supplies the
/// measured width and the column count.
enum MediaMosaicLayout {
    /// Narrowest shape a tile may take, as width / height: twice as tall as
    /// wide. A tall screenshot would otherwise be a column-long sliver.
    static let minAspect: Double = 0.5
    /// Widest shape a tile may take: a panorama would otherwise be a line.
    static let maxAspect: Double = 2.0

    /// `aspect` limited to what a tile may show; 1 (square) when unknown.
    static func clampedAspect(_ aspect: Double?) -> Double {
        guard let aspect, aspect.isFinite, aspect > 0 else { return 1 }
        return min(max(aspect, minAspect), maxAspect)
    }

    /// Width of one column once the gaps are taken out.
    static func columnWidth(forWidth width: Double, columns: Int, spacing: Double) -> Double {
        guard columns > 0 else { return max(0, width) }
        return max(0, (width - spacing * Double(columns - 1)) / Double(columns))
    }

    /// Height of a tile `columnWidth` wide, in whole points.
    static func tileHeight(columnWidth: Double, aspect: Double?) -> Double {
        (columnWidth / clampedAspect(aspect)).rounded()
    }

    /// Deals `items` into `columns` columns, each going to the column that is
    /// shortest so far. Ties go to the leftmost column, so the first items
    /// read across the top row in order. Order within a column is kept, and
    /// appending items never moves the ones already placed (a new page of
    /// media does not reshuffle what is on screen).
    static func distribute<T>(_ items: [T], columns: Int, spacing: Double,
                              aspect: (T) -> Double?) -> [[T]] {
        let count = max(1, columns)
        var buckets: [[T]] = Array(repeating: [], count: count)
        var filled = [Double](repeating: 0, count: count)
        for item in items {
            var shortest = 0
            for index in 1..<count where filled[index] < filled[shortest] - 0.0001 {
                shortest = index
            }
            buckets[shortest].append(item)
            // Unit-width heights: every column is the same width, so the
            // width cancels out of which column is shortest.
            filled[shortest] += 1 / clampedAspect(aspect(item)) + spacing / 100
        }
        return buckets
    }

    // MARK: - Placed tiles and slices

    /// One tile's box inside its run, in points from the run's top-left.
    struct Placement: Equatable {
        let index: Int
        let column: Int
        let y: Double
        let height: Double
    }

    /// Every tile's box for a run `columnWidth` wide: the same columns
    /// `distribute` deals, stacked with `rowSpacing` between tiles. Returns the
    /// boxes in item order and the run's height (its tallest column).
    static func place(aspects: [Double?], columns: Int, columnWidth: Double, spacing: Double,
                      rowSpacing: Double) -> (tiles: [Placement], height: Double) {
        let indexed = Array(aspects.enumerated())
        let buckets = distribute(indexed, columns: columns, spacing: spacing) { $0.element }
        var tiles = [Placement?](repeating: nil, count: aspects.count)
        var height = 0.0
        for (column, bucket) in buckets.enumerated() {
            var y = 0.0
            for (n, entry) in bucket.enumerated() {
                if n > 0 { y += rowSpacing }
                let h = tileHeight(columnWidth: columnWidth, aspect: entry.element)
                tiles[entry.offset] = Placement(index: entry.offset, column: column, y: y, height: h)
                y += h
            }
            height = max(height, y)
        }
        return (tiles.compactMap { $0 }, height)
    }

    /// Cuts a run `height` tall into slices `slice` tall (the last one
    /// shorter) and lists, for each, the tiles that reach into it. A tile
    /// across a cut is listed in both slices; each draws its own part.
    ///
    /// Why slices: the grid's lazy stack guesses the height of rows it has not
    /// built from the ones it has. With a whole month as one row, a 40,000 pt
    /// month next to a 600 pt one made that guess swing by hundreds of
    /// thousands of points mid-scroll, and the list jumped back a month
    /// (Logen, 118). Rows of one height make the guess exact.
    static func slices(of tiles: [Placement], height: Double, slice: Double) -> [[Placement]] {
        guard height > 0, slice > 0 else { return [] }
        let count = Int((height / slice).rounded(.up))
        var out = [[Placement]](repeating: [], count: count)
        for tile in tiles where tile.height > 0 {
            let first = max(0, Int((tile.y / slice).rounded(.down)))
            // A tile ending exactly on a cut does not reach the next slice.
            let last = min(count - 1, Int(((tile.y + tile.height) / slice).rounded(.up)) - 1)
            guard first <= last else { continue }
            for k in first...last { out[k].append(tile) }
        }
        return out
    }

    /// The whole grid as one tall page: each run's heading (all but the
    /// first, which the pinned heading shows) and its tiles, stacked with
    /// `gap` above and below every run. `pieces` uses `Placement` with
    /// `index` = the run and `column` = -1 for a heading.
    struct Page: Equatable {
        struct Piece: Equatable {
            let run: Int
            /// Index into the run's tiles; nil for the run's heading.
            let tile: Int?
            let box: Placement
        }
        let pieces: [Piece]
        /// Where each run's heading would sit (its top), first run at 0.
        let runTops: [Double]
        let height: Double
    }

    static func page(runs: [(tiles: [Placement], height: Double)], headingHeight: Double, gap: Double) -> Page {
        var pieces: [Page.Piece] = []
        var tops: [Double] = []
        var y = 0.0
        for (run, entry) in runs.enumerated() {
            tops.append(y)
            if run > 0 {
                pieces.append(.init(run: run, tile: nil,
                                    box: Placement(index: pieces.count, column: -1, y: y, height: headingHeight)))
                y += headingHeight
            }
            y += gap
            for (n, tile) in entry.tiles.enumerated() {
                pieces.append(.init(run: run, tile: n,
                                    box: Placement(index: pieces.count, column: tile.column,
                                                   y: y + tile.y, height: tile.height)))
            }
            y += entry.height + gap
        }
        return Page(pieces: pieces, runTops: tops, height: y)
    }

    /// The run whose heading belongs pinned at the top when the page is
    /// scrolled `offset` points: the last run whose heading has reached the
    /// pinned one.
    static func run(atOffset offset: Double, runTops: [Double]) -> Int {
        var current = 0
        for (run, top) in runTops.enumerated() where run > 0 && top <= offset { current = run }
        return current
    }

    // MARK: - Known sizes

    /// width / height from the note's NIP-92 `imeta` tag for this media.
    /// The tag is matched by its `url`, or by the blob hash (`x`, or a `url`
    /// holding it), since the tab may show a mirror's address for the file.
    static func aspect(tags: [[String]]?, url: URL, hash: String?) -> Double? {
        guard let tags else { return nil }
        let urlString = url.absoluteString
        for tag in tags where tag.first == "imeta" {
            var tagURL: String?
            var x: String?
            var dim: String?
            for field in tag.dropFirst() {
                guard let space = field.firstIndex(of: " ") else { continue }
                let value = field[field.index(after: space)...].trimmingCharacters(in: .whitespaces)
                switch field[..<space] {
                case "url": tagURL = value
                case "x": x = value.lowercased()
                case "dim": dim = value
                default: continue
                }
            }
            let sameURL = tagURL == urlString
            let sameHash = hash.map { h in x == h || (tagURL?.lowercased().contains(h) ?? false) } ?? false
            guard sameURL || sameHash, let dim, let ratio = aspect(fromDim: dim) else { continue }
            return ratio
        }
        return nil
    }

    /// width / height from an imeta `dim` value such as `1920x1080`.
    static func aspect(fromDim dim: String) -> Double? {
        let parts = dim.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]),
              w > 0, h > 0 else { return nil }
        return w / h
    }

    /// width / height as the photo is shown: EXIF orientations 5 to 8 turn
    /// the picture a quarter, so its stored width is its shown height.
    static func shownAspect(pixelWidth: Double, pixelHeight: Double, orientation: Int) -> Double? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return (5...8).contains(orientation) ? pixelHeight / pixelWidth : pixelWidth / pixelHeight
    }

    /// width / height of an image file, read from its header only (no decode).
    static func imageFileAspect(at fileURL: URL) -> Double? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return shownAspect(pixelWidth: w, pixelHeight: h, orientation: orientation)
    }
}

/// Shapes the Media tab has learned, by blob hash (or address when there is
/// no hash). The local scan fills it from each photo's file header off the
/// main thread, so the grid can size a tile before the photo loads.
final class MediaMosaicSizes: @unchecked Sendable {
    static let shared = MediaMosaicSizes()

    private let lock = NSLock()
    private var aspects: [String: Double] = [:]

    func aspect(for key: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return aspects[key]
    }

    func record(_ aspect: Double, for key: String) {
        guard aspect.isFinite, aspect > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        aspects[key] = aspect
    }

    /// Reads the file's header once and keeps its shape under `key`.
    func recordImageFile(_ fileURL: URL, key: String) {
        if aspect(for: key) != nil { return }
        if let aspect = MediaMosaicLayout.imageFileAspect(at: fileURL) { record(aspect, for: key) }
    }
}
