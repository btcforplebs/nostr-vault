import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MediaLogic

/// Masonry maths for the Vault's Media tab mosaic.
final class MediaMosaicLayoutTests: XCTestCase {

    // MARK: - Shapes

    func testUnknownShapeIsSquare() {
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(nil), 1)
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(0), 1)
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(.nan), 1)
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(-2), 1)
    }

    func testExtremeShapesAreLimited() {
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(10), MediaMosaicLayout.maxAspect)
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(0.1), MediaMosaicLayout.minAspect)
        XCTAssertEqual(MediaMosaicLayout.clampedAspect(0.75), 0.75)
    }

    func testTileHeightFollowsShapeInWholePoints() {
        XCTAssertEqual(MediaMosaicLayout.tileHeight(columnWidth: 120, aspect: 0.75), 160)
        XCTAssertEqual(MediaMosaicLayout.tileHeight(columnWidth: 120, aspect: 4.0 / 3.0), 90)
        XCTAssertEqual(MediaMosaicLayout.tileHeight(columnWidth: 120, aspect: nil), 120)
        XCTAssertEqual(MediaMosaicLayout.tileHeight(columnWidth: 121, aspect: 16.0 / 9.0), 68)
    }

    func testColumnWidthTakesOutGaps() {
        // iPhone: 393 pt less 16 pt padding, three columns, 6 pt gaps.
        XCTAssertEqual(MediaMosaicLayout.columnWidth(forWidth: 377, columns: 3, spacing: 6), 121.666, accuracy: 0.01)
        XCTAssertEqual(MediaMosaicLayout.columnWidth(forWidth: 0, columns: 4, spacing: 8), 0)
        XCTAssertEqual(MediaMosaicLayout.columnWidth(forWidth: 100, columns: 0, spacing: 8), 100)
    }

    // MARK: - Columns

    func testFirstRowReadsLeftToRight() {
        let cols = MediaMosaicLayout.distribute(Array(0..<3), columns: 3, spacing: 6) { _ in 1 }
        XCTAssertEqual(cols, [[0], [1], [2]])
    }

    func testTallTileSendsNextItemsToShorterColumns() {
        // 0 is twice as tall as wide; 1 and 2 are wide. Column 0 is tallest,
        // so 3 goes under whichever of the others is shortest (1, leftmost tie).
        let shapes: [Double] = [0.5, 2, 2, 1, 1]
        let cols = MediaMosaicLayout.distribute(Array(0..<5), columns: 3, spacing: 6) { shapes[$0] }
        XCTAssertEqual(cols, [[0], [1, 3], [2, 4]])
    }

    func testEveryItemOnceAndOrderKeptInEachColumn() {
        let items = Array(0..<150)
        let cols = MediaMosaicLayout.distribute(items, columns: 4, spacing: 8) { Double(($0 % 5) + 1) / 3 }
        XCTAssertEqual(cols.flatMap { $0 }.sorted(), items)
        for col in cols { XCTAssertEqual(col, col.sorted()) }
    }

    func testAppendingItemsNeverMovesPlacedOnes() {
        let shape: (Int) -> Double? = { [0.75, 1.33, 1, 0.5, 1.78][$0 % 5] }
        let first = MediaMosaicLayout.distribute(Array(0..<60), columns: 3, spacing: 6, aspect: shape)
        let more = MediaMosaicLayout.distribute(Array(0..<120), columns: 3, spacing: 6, aspect: shape)
        for (a, b) in zip(first, more) { XCTAssertEqual(Array(b.prefix(a.count)), a) }
    }

    func testColumnsStayBalanced() {
        let shape: (Int) -> Double? = { [0.75, 1.33, 1, 0.5, 1.78, nil][$0 % 6] }
        let cols = MediaMosaicLayout.distribute(Array(0..<150), columns: 3, spacing: 6, aspect: shape)
        let heights = cols.map { $0.reduce(0.0) { $0 + 1 / MediaMosaicLayout.clampedAspect(shape($1)) } }
        // No column is more than one tallest tile (2 units) longer than another.
        XCTAssertLessThanOrEqual(heights.max()! - heights.min()!, 2.0)
    }

    func testOneColumnAndZeroColumnsKeepOrder() {
        XCTAssertEqual(MediaMosaicLayout.distribute([1, 2, 3], columns: 1, spacing: 8) { _ in 1 }, [[1, 2, 3]])
        XCTAssertEqual(MediaMosaicLayout.distribute([1, 2, 3], columns: 0, spacing: 8) { _ in 1 }, [[1, 2, 3]])
    }

    // MARK: - Known sizes

    private let blobHash = String(repeating: "ab", count: 32)

    func testImetaDimByURL() {
        let url = URL(string: "https://media.example/\(blobHash).jpg")!
        let tags = [["p", "x"], ["imeta", "url https://media.example/\(blobHash).jpg", "dim 3024x4032", "m image/jpeg"]]
        XCTAssertEqual(MediaMosaicLayout.aspect(tags: tags, url: url, hash: nil)!, 0.75, accuracy: 0.0001)
    }

    func testImetaDimByHashWhenShownFromAMirror() {
        let shown = URL(string: "http://127.0.0.1:3355/\(blobHash)")!
        let byX = [["imeta", "url https://other.example/file.jpg", "x \(blobHash.uppercased())", "dim 1920x1080"]]
        XCTAssertEqual(MediaMosaicLayout.aspect(tags: byX, url: shown, hash: blobHash)!, 16.0 / 9.0, accuracy: 0.0001)
        let byURL = [["imeta", "url https://blossom.example/\(blobHash).png", "dim 1000x500"]]
        XCTAssertEqual(MediaMosaicLayout.aspect(tags: byURL, url: shown, hash: blobHash)!, 2, accuracy: 0.0001)
    }

    func testImetaForAnotherFileOrBadDimIsIgnored() {
        let url = URL(string: "https://media.example/\(blobHash).jpg")!
        let other = [["imeta", "url https://media.example/other.jpg", "dim 100x400"]]
        XCTAssertNil(MediaMosaicLayout.aspect(tags: other, url: url, hash: blobHash))
        let bad = [["imeta", "url https://media.example/\(blobHash).jpg", "dim 0x400"],
                   ["imeta", "url https://media.example/\(blobHash).jpg", "dim wide"]]
        XCTAssertNil(MediaMosaicLayout.aspect(tags: bad, url: url, hash: blobHash))
        XCTAssertNil(MediaMosaicLayout.aspect(tags: nil, url: url, hash: blobHash))
    }

    func testRotatedPhotoSwapsSides() {
        XCTAssertEqual(MediaMosaicLayout.shownAspect(pixelWidth: 4032, pixelHeight: 3024, orientation: 1)!, 4.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(MediaMosaicLayout.shownAspect(pixelWidth: 4032, pixelHeight: 3024, orientation: 6)!, 0.75, accuracy: 0.0001)
        XCTAssertNil(MediaMosaicLayout.shownAspect(pixelWidth: 0, pixelHeight: 3024, orientation: 1))
    }

    func testFileHeaderShapeIsRecorded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(blobHash)
        let ctx = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let sizes = MediaMosaicSizes()
        sizes.recordImageFile(file, key: blobHash)
        XCTAssertEqual(sizes.aspect(for: blobHash)!, 1.5, accuracy: 0.0001)
        sizes.recordImageFile(dir.appendingPathComponent("missing"), key: "missing")
        XCTAssertNil(sizes.aspect(for: "missing"))
    }

    // MARK: - Placed tiles and slices (Logen 118: the picker jumped back a month)

    func testPlaceStacksEachColumnWithGaps() {
        // Squares 100 wide, 2 columns: 0 left, 1 right, 2 left, 3 right.
        let placed = MediaMosaicLayout.place(aspects: [1, 1, 1, 0.5], columns: 2, columnWidth: 100,
                                             spacing: 6, rowSpacing: 8)
        XCTAssertEqual(placed.tiles.map(\.column), [0, 1, 0, 1])
        XCTAssertEqual(placed.tiles.map(\.y), [0, 0, 108, 108])
        XCTAssertEqual(placed.tiles.map(\.height), [100, 100, 100, 200])
        XCTAssertEqual(placed.height, 308)
    }

    func testPlaceDealsTheSameColumnsAsDistribute() {
        let aspects: [Double?] = (0..<200).map { [0.46, 1, 1.33, 0.75, nil, 1.78][$0 % 6] }
        let dealt = MediaMosaicLayout.distribute(Array(aspects.indices), columns: 3, spacing: 6) { aspects[$0] }
        let placed = MediaMosaicLayout.place(aspects: aspects, columns: 3, columnWidth: 121, spacing: 6, rowSpacing: 8)
        for (column, bucket) in dealt.enumerated() {
            XCTAssertEqual(placed.tiles.filter { $0.column == column }.map(\.index), bucket)
        }
    }

    func testEverySliceButTheLastIsOneHeightAndCoversTheRun() {
        let aspects: [Double?] = (0..<375).map { [0.46, 1, 1.33, 0.75][$0 % 4] }
        let placed = MediaMosaicLayout.place(aspects: aspects, columns: 3, columnWidth: 121, spacing: 6, rowSpacing: 8)
        let slices = MediaMosaicLayout.slices(of: placed.tiles, height: placed.height, slice: 303)
        XCTAssertEqual(slices.count, Int((placed.height / 303).rounded(.up)))
        // Every tile is drawn, and by every slice its box reaches into.
        for tile in placed.tiles {
            let holders = slices.indices.filter { slices[$0].contains(tile) }
            XCTAssertFalse(holders.isEmpty, "tile \(tile.index) is in no slice")
            for k in holders {
                let top = Double(k) * 303
                XCTAssertTrue(tile.y < top + 303 && tile.y + tile.height > top, "tile \(tile.index) not in slice \(k)")
            }
            XCTAssertEqual(holders, Array(holders.first!...holders.last!), "tile \(tile.index) skips a slice")
        }
    }

    func testTileEndingOnACutStaysInItsSlice() {
        let tiles = [MediaMosaicLayout.Placement(index: 0, column: 0, y: 0, height: 100),
                     MediaMosaicLayout.Placement(index: 1, column: 0, y: 100, height: 100)]
        let slices = MediaMosaicLayout.slices(of: tiles, height: 200, slice: 100)
        XCTAssertEqual(slices.map { $0.map(\.index) }, [[0], [1]])
    }

    func testEmptyRunHasNoSlices() {
        XCTAssertTrue(MediaMosaicLayout.slices(of: [], height: 0, slice: 300).isEmpty)
        let placed = MediaMosaicLayout.place(aspects: [], columns: 3, columnWidth: 121, spacing: 6, rowSpacing: 8)
        XCTAssertEqual(placed.height, 0)
        XCTAssertTrue(placed.tiles.isEmpty)
    }
    func testPageStacksRunsUnderTheirHeadings() {
        let a = MediaMosaicLayout.place(aspects: [1, 1], columns: 2, columnWidth: 100, spacing: 6, rowSpacing: 8)
        let b = MediaMosaicLayout.place(aspects: [1], columns: 2, columnWidth: 100, spacing: 6, rowSpacing: 8)
        let page = MediaMosaicLayout.page(runs: [a, b], headingHeight: 34, gap: 8)
        // Run 0: no heading (the pinned one shows it), gap, 100 of tiles, gap.
        // Run 1: heading at 116, gap, tile at 158, gap.
        XCTAssertEqual(page.runTops, [0, 116])
        XCTAssertEqual(page.pieces.map(\.box.y), [8, 8, 116, 158])
        XCTAssertEqual(page.pieces.map(\.tile), [0, 1, nil, 0])
        XCTAssertEqual(page.pieces.map(\.box.index), [0, 1, 2, 3])
        XCTAssertEqual(page.height, 266)
    }

    func testPinnedRunFollowsTheOffset() {
        let tops = [0.0, 116, 500]
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: 0, runTops: tops), 0)
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: 115, runTops: tops), 0)
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: 116, runTops: tops), 1)
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: 499, runTops: tops), 1)
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: 9_000, runTops: tops), 2)
        // Scrolled back up past the top (rubber band) stays on the first run.
        XCTAssertEqual(MediaMosaicLayout.run(atOffset: -70, runTops: tops), 0)
    }

    /// The point of the page: every row the lazy stack sees is one height
    /// (only the last is shorter), however unequal the months are.
    func testPageSlicesAreOneHeightAcrossUnequalMonths() {
        let big = MediaMosaicLayout.place(aspects: (0..<375).map { [0.46, 1, 1.33][$0 % 3] }, columns: 3,
                                          columnWidth: 121, spacing: 6, rowSpacing: 8)
        let small = MediaMosaicLayout.place(aspects: [1, 2], columns: 3, columnWidth: 121, spacing: 6, rowSpacing: 8)
        let page = MediaMosaicLayout.page(runs: [small, big, small, small, big], headingHeight: 34, gap: 8)
        let slices = MediaMosaicLayout.slices(of: page.pieces.map(\.box), height: page.height, slice: 303)
        XCTAssertEqual(Double(slices.count - 1) * 303 < page.height, true)
        XCTAssertEqual(Double(slices.count) * 303 >= page.height, true)
        XCTAssertTrue(slices.allSatisfy { !$0.isEmpty })
        // Every heading but the first is on the page, in some slice.
        let headings = page.pieces.filter { $0.tile == nil }
        XCTAssertEqual(headings.count, 4)
        for h in headings { XCTAssertTrue(slices.contains { $0.contains(h.box) }) }
    }

    // MARK: - Slice wiring (Tron, #3662)

    private func appSource(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp").standardized
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// A slice keys its tiles by item and headings by title, never by place
    /// on the page: one insert above would otherwise re-key every tile below.
    func testSliceKeysTilesByWhatTheyAreNotWhereTheySit() throws {
        let columns = try appSource("Views/MediaGallery/MediaMosaicColumns.swift")
        XCTAssertFalse(columns.contains("id: \\.box.index"))
        XCTAssertTrue(columns.contains("id: \\.key"))
        XCTAssertTrue(columns.contains("if let item = item(piece) { return .tile(item.id) }"))
        XCTAssertTrue(columns.contains("return .heading(titles[piece.run])"))
    }

    /// A tile across a cut is drawn twice: only the copy holding its top is a
    /// zoom source, and no copy grows on hover past the slice's clip.
    func testCopiesAcrossACutNeitherZoomTwiceNorGrowByHalves() throws {
        let columns = try appSource("Views/MediaGallery/MediaMosaicColumns.swift")
        XCTAssertTrue(columns.contains(".environment(\\.mediaZoomNamespace, box.y < top ? nil : zoomNamespace)"))
        let sections = try appSource("Views/MediaGallery/MediaMosaicSections.swift")
        XCTAssertTrue(sections.contains(".environment(\\.mediaTileGrowsOnHover, false)"))
        let tile = try appSource("Views/Components/MediaGridItem.swift")
        XCTAssertTrue(tile.contains(".scaleEffect(isHovered && growsOnHover ? Motion.scale(1.04) : 1.0)"))
    }

    /// The pinned title is worked out again when the runs change without a scroll.
    func testPinnedTitleFollowsAFilterChange() throws {
        let sections = try appSource("Views/MediaGallery/MediaMosaicSections.swift")
        XCTAssertTrue(sections.contains(".onChange(of: tops) { _, tops in"))
        XCTAssertTrue(sections.contains("MediaMosaicLayout.run(atOffset: pinnedOffset.value, runTops: tops)"))
    }
}
