import XCTest
@testable import MediaLogic

/// NV 3.5 media engine rules (Logen 84f52f3e, 677c419b). The same vectors as
/// web `test/media-policy.test.mjs` and `docs/media-engine-rules.md`.
final class MediaPolicyTests: XCTestCase {
    func testLowDataSwitch() {
        XCTAssertEqual(MediaPolicy.LowDataMode.normalized(nil), .auto)
        XCTAssertEqual(MediaPolicy.LowDataMode.normalized("bogus"), .auto)
        XCTAssertEqual(MediaPolicy.LowDataMode.normalized("on"), .on)
        XCTAssertTrue(MediaPolicy.lowDataOn(mode: .auto, constrained: true))
        XCTAssertFalse(MediaPolicy.lowDataOn(mode: .auto, constrained: false))
        XCTAssertTrue(MediaPolicy.lowDataOn(mode: .on, constrained: false))
        XCTAssertFalse(MediaPolicy.lowDataOn(mode: .off, constrained: true))
        XCTAssertEqual(HavenConfig().lowDataMode, "auto")
    }

    func testPhotosAsTodayWithLowDataOff() {
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: 9_000_000, hasSmall: false, lowData: false), .original)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: nil, hasSmall: true, lowData: false), .small)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .chat, bytes: 30_000_000, hasSmall: false, lowData: false), .original)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .feed, bytes: 2_000_000, hasSmall: true, lowData: false), .original)
        XCTAssertEqual(MediaPolicy.photoReadCap(source: .original, lowData: false), 0)
    }

    func testPhotosInLowData() {
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: nil, hasSmall: true, lowData: true), .small)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .feed, bytes: 9_000_000, hasSmall: true, lowData: true), .small)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: 4_000_000, hasSmall: false, lowData: true), .original)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: 5_000_000, hasSmall: false, lowData: true), .original)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .grid, bytes: 6_000_000, hasSmall: false, lowData: true), .tap)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .chat, bytes: nil, hasSmall: false, lowData: true), .original)
        XCTAssertEqual(MediaPolicy.photoReadCap(source: .original, lowData: true), MediaPolicy.lowDataPhotoCap)
        XCTAssertEqual(MediaPolicy.photoReadCap(source: .small, lowData: true), 0)
        // A tap reads the whole original, whatever its size (Tron #3598 review 1).
        XCTAssertEqual(MediaPolicy.photoReadCap(source: .original, lowData: true, tapped: true), 0)
        // A tap or a full-size view always loads the original.
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .feed, bytes: 9_000_000, hasSmall: false, lowData: true, tapped: true), .original)
        XCTAssertEqual(MediaPolicy.photoSource(purpose: .full, bytes: 9_000_000, hasSmall: true, lowData: true), .original)
    }

    func testVideosNeverAutoplay() {
        XCTAssertFalse(MediaPolicy.videosAutoplay)
        XCTAssertEqual(MediaPolicy.videoPlan(bytes: 5_000_000, lowData: false), .preload)
        XCTAssertEqual(MediaPolicy.videoPlan(bytes: 10_000_000, lowData: false), .preload)
        XCTAssertEqual(MediaPolicy.videoPlan(bytes: 10_000_001, lowData: false), .stillThenTap)
        XCTAssertEqual(MediaPolicy.videoPlan(bytes: nil, lowData: false), .stillThenTap)
        XCTAssertEqual(MediaPolicy.videoPlan(bytes: 1_000_000, lowData: true), .stillOnly)
    }

    func testDecorAndLabels() {
        XCTAssertTrue(MediaPolicy.loadsDecor(lowData: false))
        XCTAssertFalse(MediaPolicy.loadsDecor(lowData: true))
        XCTAssertNil(MediaPolicy.sizeLabel(nil))
        XCTAssertNotNil(MediaPolicy.sizeLabel(6_200_000))
    }

    func testImetaHintsCarrySizeSmallCopyAndHash() {
        let x = String(repeating: "Ab", count: 32)
        let tag = ["imeta", "url https://h.example/a.jpg", "size 6200000", "thumb https://h.example/a.thumb.webp",
                   "image https://h.example/a.preview.jpg", "x \(x)", "dim 4032x3024"]
        let (url, hint) = try! XCTUnwrap(MediaHints.parse(imeta: tag))
        XCTAssertEqual(url.absoluteString, "https://h.example/a.jpg")
        XCTAssertEqual(hint.bytes, 6_200_000)
        XCTAssertEqual(hint.smallCopy?.absoluteString, "https://h.example/a.thumb.webp")
        XCTAssertEqual(hint.image?.absoluteString, "https://h.example/a.preview.jpg")
        XCTAssertEqual(hint.sha256, x.lowercased())

        let onlyImage = MediaHints.parse(imeta: ["imeta", "url https://h.example/b.jpg", "image https://h.example/b.p.jpg"])
        XCTAssertEqual(onlyImage?.1.smallCopy?.absoluteString, "https://h.example/b.p.jpg")

        let odd = MediaHints.parse(imeta: ["imeta", "url https://h.example/c.jpg", "thumb data:abc", "size -3", "x nothex"])
        XCTAssertNil(odd, "nothing usable: a non-web thumb, a bad size and a bad hash are dropped")
    }
}
