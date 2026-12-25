import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import MediaLogic

/// Photos, videos and links on their way into a note.
@MainActor
final class ComposerPickedMediaTests: XCTestCase {
    // MARK: Still being read when Post is tapped

    func testPostWaitsForAPhotoStillBeingRead() async {
        let picks = PickedLoads()
        var attached = false
        picks.begin()
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000)
            attached = true
            picks.end()
        }
        let arrived = await picks.allArrived()
        XCTAssertTrue(arrived)
        XCTAssertTrue(attached, "Post went on before the photo was attached")
    }

    func testPostStopsWhenAPhotoCouldNotBeRead() async {
        let picks = PickedLoads()
        picks.begin()
        picks.begin()
        Task {
            picks.end(failed: true)
            await Task.yield()
            picks.end()
        }
        let arrived = await picks.allArrived()
        XCTAssertFalse(arrived)
        // The person saw why; a second tap goes ahead without it.
        let second = await picks.allArrived()
        XCTAssertTrue(second)
    }

    func testClosingTheComposerDropsWhatArrivesLater() async {
        let picks = PickedLoads()
        picks.begin()
        Task { picks.close() }
        let arrived = await picks.allArrived()
        XCTAssertFalse(arrived)
        XCTAssertTrue(picks.isClosed)
        picks.reopen()
        XCTAssertFalse(picks.isClosed)
    }

    // MARK: Taking back what went up

    func testADeleteHeldBackByAnotherUploadStillHappens() {
        // Two photos, the first one up, the second still going; then Discard.
        var held = HeldUploadDeletes()
        held.hold("first")
        XCTAssertEqual(held.ready(anyUnfinished: true), [])
        XCTAssertEqual(held.ready(anyUnfinished: false), ["first"])
        XCTAssertEqual(held.ready(anyUnfinished: false), [], "asked for twice")
    }

    // MARK: Pasted links

    private func answer(status: Int = 200, _ type: String?, _ ext: String, _ head: String = "\u{89}PNG",
                        bytes: Int = 1000) -> Result<String, PastedMedia.Refusal> {
        PastedMedia.fileExtension(status: status, contentType: type, linkExtension: ext,
                                  head: Data(head.utf8), byteCount: bytes)
    }

    func testAnErrorPageIsNotAPicture() {
        XCTAssertEqual(answer(status: 404, "text/html", "jpg"), .failure(.status(404)))
        XCTAssertEqual(answer(status: 403, "image/jpeg", "jpg"), .failure(.status(403)))
        XCTAssertEqual(answer("text/html; charset=utf-8", "png"), .failure(.notMedia))
        XCTAssertEqual(answer("image/jpeg", "jpg", "\n<!DOCTYPE html><html>"), .failure(.notMedia))
        XCTAssertEqual(answer("image/jpeg", "jpg", "", bytes: 0), .failure(.notMedia))
    }

    func testARealMediaLinkIsTaken() {
        XCTAssertEqual(answer("image/jpeg", "jpg"), .success("jpg"))
        XCTAssertEqual(answer("image/webp; q=1", ""), .success("webp"))
        XCTAssertEqual(answer("image/webp", "jpg"), .success("webp"), "labelled by what came, not by the link")
        XCTAssertEqual(answer("application/octet-stream", "PNG"), .success("png"))
        XCTAssertEqual(answer("video/mp4", "", bytes: 900_000_000), .success("mp4"))
        XCTAssertEqual(answer("application/octet-stream", "bin"), .failure(.notMedia))
        XCTAssertEqual(answer("image/png", "png", bytes: 60 * 1024 * 1024), .failure(.tooBig))
    }

    // MARK: A TIFF on the Mac clipboard

    private func tiff(alpha: Bool) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8,
                                                 samplesPerPixel: alpha ? 4 : 3, hasAlpha: alpha, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.tiffRepresentation)
    }

    private func type(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) as String?
    }

    func testAPastedTIFFBecomesAPictureEveryoneCanOpen() throws {
        XCTAssertEqual(type(of: PastedMedia.readable(try tiff(alpha: false))), UTType.jpeg.identifier)
        let clear = PastedMedia.readable(try tiff(alpha: true))
        XCTAssertEqual(type(of: clear), UTType.png.identifier)
        XCTAssertEqual(NSBitmapImageRep(data: clear)?.pixelsWide, 40)
        XCTAssertEqual(PastedMedia.readable(clear), clear, "a PNG stays byte for byte")
    }

    // MARK: Typing while the note goes out

    func testTypingIsRefusedWhileTheNoteGoesOut() {
        func editor(locked: Bool) -> ComposeTextView.Coordinator {
            ComposeTextView(text: .constant("hi"), selection: .constant(NSRange()), isFocused: .constant(true),
                            fontSize: 16, minHeight: 200, isLocked: locked).makeCoordinator()
        }
        let view = NSTextView()
        view.string = "hi"
        for locked in [true, false] {
            let coordinator = editor(locked: locked)
            view.delegate = coordinator
            view.insertText("!", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertEqual(view.string, locked ? "hi" : "!hi")
        }
    }
}
