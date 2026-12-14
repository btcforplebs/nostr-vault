import SwiftUI

/// The Vault's media grid laid out once, as one tall page: every run's
/// heading and every tile at its place (`MediaMosaicLayout.page`), cut into
/// slices of one height that the grid's lazy stack shows as rows.
///
/// Rows of one height are the point. A lazy stack guesses the height of rows
/// it has not built from the ones it has; with a whole month as one row, a
/// 40,000 pt month beside a 600 pt one swung the guessed length by hundreds
/// of thousands of points mid-scroll, and the list re-anchored a month back
/// (Logen, iPhone 18, 118). Identical rows leave it nothing to guess.
struct MediaMosaicPage: Equatable {
    let runs: [[MediaItem]]
    let aspects: [[Double]]
    let titles: [String]
    let layout: MediaMosaicLayout.Page
    let slices: [[MediaMosaicLayout.Page.Piece]]
    let sliceHeight: Double
    let columnWidth: Double

    static let empty = MediaMosaicPage(runs: [], aspects: [], titles: [],
                                       layout: .init(pieces: [], runTops: [], height: 0),
                                       slices: [], sliceHeight: 0, columnWidth: 0)

    init(runs: [[MediaItem]], aspects: [[Double]], titles: [String], layout: MediaMosaicLayout.Page,
         slices: [[MediaMosaicLayout.Page.Piece]], sliceHeight: Double, columnWidth: Double) {
        self.runs = runs; self.aspects = aspects; self.titles = titles; self.layout = layout
        self.slices = slices; self.sliceHeight = sliceHeight; self.columnWidth = columnWidth
    }

    init(sections: [MediaDateSection], columns: Int, columnWidth: Double, spacing: Double,
         rowSpacing: Double, headingHeight: Double, sliceHeight: Double) {
        let runs = sections.map(\.items)
        let aspects = runs.map { $0.map { MediaMosaicLayout.clampedAspect(MediaMosaicColumns.aspect(of: $0)) } }
        let placed = aspects.map {
            MediaMosaicLayout.place(aspects: $0, columns: columns, columnWidth: columnWidth,
                                    spacing: spacing, rowSpacing: rowSpacing)
        }
        let layout = MediaMosaicLayout.page(runs: placed, headingHeight: headingHeight, gap: rowSpacing)
        let cut = MediaMosaicLayout.slices(of: layout.pieces.map(\.box), height: layout.height, slice: sliceHeight)
        self.init(runs: runs, aspects: aspects, titles: sections.map(\.title), layout: layout,
                  slices: cut.map { $0.map { layout.pieces[$0.index] } },
                  sliceHeight: sliceHeight, columnWidth: columnWidth)
    }

    func item(_ piece: MediaMosaicLayout.Page.Piece) -> MediaItem? {
        piece.tile.map { runs[piece.run][$0] }
    }

    /// What a piece is, not where it sits: a tile by its item, a heading by
    /// its title. Keyed by place, one insert or delete above would re-key
    /// every tile after it, so images reload and a tile's open delete dialog
    /// or mirror spinner is dropped (Tron, #3662).
    enum Key: Hashable {
        case tile(MediaItem.ID)
        case heading(String)
    }

    func key(_ piece: MediaMosaicLayout.Page.Piece) -> Key {
        if let item = item(piece) { return .tile(item.id) }
        return .heading(titles[piece.run])
    }
}

/// One slice of the page: the headings and tiles that reach into it, each at
/// its place on the page and clipped to the slice. A tile across a cut is
/// drawn by both slices, each showing its own part, so the seam lines up.
struct MediaMosaicSlice<Cell: View>: View {
    let page: MediaMosaicPage
    let index: Int
    let spacing: CGFloat
    @ViewBuilder let cell: (MediaItem, Double) -> Cell
    @Environment(\.mediaZoomNamespace) private var zoomNamespace

    var body: some View {
        let top = Double(index) * page.sliceHeight
        let height = min(page.sliceHeight, page.layout.height - top)
        let width = CGFloat(page.columnWidth)
        ZStack(alignment: .topLeading) {
            ForEach(page.slices[index].map { (key: page.key($0), piece: $0) }, id: \.key) { entry in
                let piece = entry.piece
                let box = piece.box
                Group {
                    if let tile = piece.tile {
                        cell(page.runs[piece.run][tile], page.aspects[piece.run][tile])
                            .frame(width: width, height: CGFloat(box.height))
                            .offset(x: CGFloat(box.column) * (width + spacing))
                            // A tile across a cut is drawn twice; only the copy
                            // holding its top is the viewer's zoom source, so
                            // iOS 18+ never sees two sources for one photo.
                            .environment(\.mediaZoomNamespace, box.y < top ? nil : zoomNamespace)
                    } else {
                        MediaSectionHeader(title: page.titles[piece.run])
                            .frame(height: CGFloat(box.height))
                    }
                }
                .offset(y: CGFloat(box.y - top))
                // VoiceOver reads a tile once, from the slice its top is in.
                .accessibilityHidden(box.y < top)
            }
        }
        .frame(maxWidth: .infinity, minHeight: CGFloat(height), maxHeight: CGFloat(height), alignment: .topLeading)
        .clipped()
    }
}

/// Only a changed slice redraws: the screen above it redraws on every filter,
/// relay and feed change.
extension MediaMosaicSlice: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.index == rhs.index, lhs.spacing == rhs.spacing,
              lhs.page.columnWidth == rhs.page.columnWidth, lhs.page.sliceHeight == rhs.page.sliceHeight,
              lhs.page.layout.height == rhs.page.layout.height,
              lhs.page.slices[lhs.index] == rhs.page.slices[rhs.index] else { return false }
        return lhs.page.slices[lhs.index].allSatisfy { piece in
            lhs.page.item(piece) == rhs.page.item(piece)
                && (piece.tile != nil || lhs.page.titles[piece.run] == rhs.page.titles[piece.run])
        }
    }
}

/// Where a tile's shape comes from before it loads, and the shapes a visit
/// has already drawn with (see `MediaMosaicShown`).
enum MediaMosaicColumns {
    /// The media's shape as far as it is known before loading: the shape the
    /// local scan read from the file, then the note's imeta `dim`, then any
    /// hint a feed note left for this address. Nil draws a square.
    static func aspect(of item: MediaItem) -> Double? {
        let address = item.url.absoluteString
        // A tile keeps the shape it was first drawn with until the tab is left:
        // a shape learned later would change a passed section's height.
        if let shown = MediaMosaicShown.shared.aspect(for: address) { return shown }
        let found = lookUp(item, address: address)
        MediaMosaicShown.shared.keep(found, for: address)
        return found
    }

    private static func lookUp(_ item: MediaItem, address: String) -> Double? {
        let sizes = MediaMosaicSizes.shared
        if let known = sizes.aspect(for: address) { return known }
        let hash = MediaCacheService.blossomHash(in: item.url)
        let found = hash.flatMap(sizes.aspect(for:))
            ?? MediaMosaicLayout.aspect(tags: item.tags, url: item.url, hash: hash)
            ?? MediaHints.shared.hint(for: item.url)?.aspectRatio.map(Double.init)
        // Kept under the address too, so the next pass skips the hash match.
        if let found { sizes.record(found, for: address) }
        return found
    }
}

/// The shapes this visit to the Media tab has drawn, nil (a square) included.
/// Cleared when the tab appears, so the next visit picks up learned shapes.
final class MediaMosaicShown: @unchecked Sendable {
    static let shared = MediaMosaicShown()
    private let lock = NSLock()
    private var shapes: [String: Double?] = [:]

    func aspect(for address: String) -> Double?? {
        lock.lock(); defer { lock.unlock() }
        return shapes[address]
    }

    func keep(_ aspect: Double?, for address: String) {
        lock.lock(); defer { lock.unlock() }
        if shapes[address] == nil { shapes[address] = .some(aspect) }
    }

    func forget() {
        lock.lock(); defer { lock.unlock() }
        shapes.removeAll()
    }
}
