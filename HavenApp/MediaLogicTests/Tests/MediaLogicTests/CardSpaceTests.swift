import SwiftUI
import XCTest
@testable import MediaLogic

/// A card is one height while it loads, once it loads and when it fails, so
/// nothing below it moves (jumps 4 and 10 of the 2026-12-22 animation audit).
@MainActor
final class CardSpaceTests: XCTestCase {
    private static let shapes: [(String, CardShape)] = [
        ("link", .link), ("song", .song), ("video", .videoCaption), ("stream", .streamCaption), ("message link", .messageLink), ("message invoice", .messageInvoice), ("message audio", .messageAudio),
    ]
    private let longText = String(repeating: "A long line that has to wrap ", count: 12)

    private func font(_ scale: CGFloat) -> (CGFloat, Font.Weight) -> Font {
        { .system(size: $0 * scale, weight: $1) }
    }

    private func height<V: View>(_ view: V, width: CGFloat = 320) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 5000)).height
    }

    private func card<V: View>(_ shape: CardShape, scale: CGFloat = 1, @ViewBuilder _ content: @escaping () -> V) -> some View {
        CardSpace(shape: shape, font: font(scale), content: content)
    }

    func testHeightIsTheSameWhateverTheCardShows() {
        for (name, shape) in Self.shapes {
            for scale in [0.85, 1, 1.4] as [CGFloat] {
                let empty = height(card(shape, scale: scale) { EmptyView() })
                XCTAssertGreaterThan(empty, 20, name)
                XCTAssertEqual(height(card(shape, scale: scale) { Text("One line") }), empty, "\(name) x\(scale): short")
                XCTAssertEqual(height(card(shape, scale: scale) { Text(self.longText) }), empty, "\(name) x\(scale): long")
                XCTAssertEqual(height(card(shape, scale: scale) { Color.red.frame(height: 400) }), empty, "\(name) x\(scale): tall")
            }
        }
    }

    /// The control for the test above: without `CardSpace` the same content is
    /// a different height, which is the jump.
    func testTheSameTextJumpsWithoutIt() {
        XCTAssertGreaterThan(height(Text(self.longText).lineLimit(2)), height(Text("One line").lineLimit(2)))
    }

    func testHeightIsNotTiedToTheWidth() {
        for (name, shape) in Self.shapes {
            XCTAssertEqual(height(card(shape) { Text(self.longText) }, width: 220),
                           height(card(shape) { Text(self.longText) }, width: 560), name)
        }
    }

    /// The fullest card fits its space, so nothing is cut off.
    func testTheFullestCardFits() {
        for (name, shape) in Self.shapes {
            for scale in [0.85, 1, 1.4] as [CGFloat] {
                let f = font(scale)
                let full = VStack(alignment: .leading, spacing: shape.spacing) {
                    ForEach(shape.lines.indices, id: \.self) { i in
                        Text(self.longText).font(f(shape.lines[i].size, shape.lines[i].weight)).lineLimit(shape.lines[i].count)
                    }
                }
                XCTAssertLessThanOrEqual(height(full), height(card(shape, scale: scale) { EmptyView() }) + 0.5, "\(name) x\(scale)")
            }
        }
    }

    func testPictureSetsTheLeastHeight() {
        XCTAssertGreaterThanOrEqual(height(card(.link, scale: 0.5) { EmptyView() }), 72)
        XCTAssertGreaterThanOrEqual(height(card(.song, scale: 0.5) { EmptyView() }), 52)
    }

    // MARK: - The cards use it

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    private func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

    func testLinkCardHoldsOneHeightInEveryState() throws {
        let src = try source("Views/Components/LinkPreviewCard.swift")
        XCTAssertEqual(count("CardSpace(shape: .link", in: src), 2, "the loaded card and the placeholder")
        XCTAssertEqual(count("holds: .link)", in: src), 1, "the failed card")
    }

    func testLinkCardReadsTheSavedPreviewBeforeItsFirstDraw() throws {
        let src = try source("Views/Components/LinkPreviewCard.swift")
        let start = try XCTUnwrap(src.range(of: "    init(url: URL) {"))
        let end = try XCTUnwrap(src.range(of: "var body: some View", range: start.upperBound..<src.endIndex))
        XCTAssertTrue(src[start.upperBound..<end.lowerBound].contains("savedPreview(for: url)"))
        // Still nothing read with previews switched off, or for a private host.
        let service = try source("Services/LinkPreviewService.swift")
        let saved = try XCTUnwrap(service.range(of: "func savedPreview(for url: URL)"))
        let body = service[saved.upperBound...]
        let off = try XCTUnwrap(body.range(of: "guard LinkPreviewSettings.isEnabled else { return nil }"))
        let host = try XCTUnwrap(body.range(of: "guard PrivateHostGuard.allows(url) else { return .failed }"))
        let cache = try XCTUnwrap(body.range(of: "memoryCache.object(forKey: key)"))
        XCTAssertLessThan(off.lowerBound, host.lowerBound)
        XCTAssertLessThan(host.lowerBound, cache.lowerBound)
    }

    func testSmallCardsHoldTheirHeight() throws {
        let song = try source("Views/Music/WavlakeTrackCard.swift")
        XCTAssertEqual(count("CardSpace(shape: .song", in: song), 2, "loading and loaded")
        XCTAssertEqual(count("holds: .song)", in: song), 1, "failed")
        XCTAssertEqual(count("CardSpace(shape: .videoCaption", in: try source("Views/Components/YouTubeLinkCard.swift")), 1)

        let live = try source("Views/LiveFeedViews.swift")
        XCTAssertTrue(live.contains("LiveStreamLinkCard(url: fallbackURL, isLoading: false)"))
        XCTAssertTrue(live.contains("LiveStreamLinkCard(url: fallbackURL, isLoading: true)"))
        XCTAssertTrue(live.contains("holdsTitleSpace: true"), "the stream in a note is its placeholder's size")
        XCTAssertTrue(try source("Views/Live/LiveStreamLinkCard.swift").contains("CardSpace(shape: .streamCaption"))
    }

    func testTranslateButtonKnowsASeenPostBeforeItsFirstDraw() throws {
        let src = try source("Views/Components/NoteTranslateButton.swift")
        let start = try XCTUnwrap(src.range(of: "    init(noteID: String"))
        let end = try XCTUnwrap(src.range(of: "var body: some View", range: start.upperBound..<src.endIndex))
        XCTAssertTrue(src[start.upperBound..<end.lowerBound].contains("languageCache.object(forKey:"))
    }
}
