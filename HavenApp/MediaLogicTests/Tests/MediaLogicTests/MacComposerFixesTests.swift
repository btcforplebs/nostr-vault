import Foundation
import XCTest
@testable import MediaLogic

/// Mac bug hunt 2026-11-05, composer follow-ups.
final class MacComposerFixesTests: XCTestCase {
    /// ⌘V attaches a copied photo or video, never in place of text.
    func testPasteAttachesOnlyAnImageOrVideoWithNoText() {
        XCTAssertTrue(ComposePasteRule.pastesMedia(types: ["public.png"]))
        XCTAssertTrue(ComposePasteRule.pastesMedia(types: ["public.tiff", "public.png"]))
        XCTAssertTrue(ComposePasteRule.pastesMedia(types: ["public.mpeg-4"]))
        XCTAssertFalse(ComposePasteRule.pastesMedia(types: ["public.utf8-plain-text"]))
        // A web page's image with its text, and a file copied in Finder (its
        // icon as TIFF beside its name and URL) stay text pastes.
        XCTAssertFalse(ComposePasteRule.pastesMedia(types: ["public.html", "public.utf8-plain-text", "public.tiff"]))
        XCTAssertFalse(ComposePasteRule.pastesMedia(types: ["public.file-url", "public.utf8-plain-text", "public.tiff"]))
        XCTAssertFalse(ComposePasteRule.pastesMedia(types: ["NSStringPboardType", "public.png"]))
    }

    /// Files copied in Finder or dropped on the text attach when all of them
    /// are photos or videos; the editor used to type their paths.
    func testPhotoAndVideoFilesAttachAndOthersStayText() throws {
        let photo = URL(fileURLWithPath: "/Users/me/a photo.JPG"), clip = URL(fileURLWithPath: "/tmp/b.mov")
        XCTAssertTrue(ComposePasteRule.attaches(files: [photo, clip]))
        XCTAssertFalse(ComposePasteRule.attaches(files: []))
        XCTAssertFalse(ComposePasteRule.attaches(files: [photo, URL(fileURLWithPath: "/tmp/c.pdf")]))
        XCTAssertFalse(ComposePasteRule.attaches(files: [URL(fileURLWithPath: "/tmp/no-extension")]))
        let editor = try AppSource.read("Views/Compose/ComposeTextView.swift")
        XCTAssertTrue(editor.contains("attach(mediaFiles(sender.draggingPasteboard)) || super.performDragOperation(sender)"))
        XCTAssertTrue(editor.contains("if attach(mediaFiles(.general)) { return }"))
    }

    /// A quoted post in a post opened from a message opens in that sheet, not
    /// in the window behind it.
    func testAQuoteInAPostFromAMessageOpensInItsSheet() throws {
        let screen = try AppSource.part(of: "Views/DM/MessageLinkScreen.swift", from: "// A sheet: links", to: "        }\n")
        XCTAssertTrue(screen.contains(".environment(\\.noteDetailSelection, nil)"))
        XCTAssertFalse(screen.contains("#if"), "on the Mac too")
    }

    /// Edit on the countdown pill from another tab goes to Feed, whose
    /// composer reopens the post.
    func testEditFromAnotherTabGoesToFeed() {
        XCTAssertTrue(PendingPostEdit.switchesToFeed(hasRequest: true, onFeed: false))
        XCTAssertFalse(PendingPostEdit.switchesToFeed(hasRequest: true, onFeed: true))
        XCTAssertFalse(PendingPostEdit.switchesToFeed(hasRequest: false, onFeed: false))
    }

    /// No screen tells people to run `pkill -9 haven`: the relay runs inside
    /// the app, so there is no such process and it killed nothing.
    func testNoScreenSaysToRunPkill() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var scanned = 0
        var offenders: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" || url.pathExtension == "xcstrings" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") where line.contains("pkill -9 haven") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue } // history in comments is fine
                offenders.append("\(url.lastPathComponent): \(trimmed)")
            }
        }
        XCTAssertGreaterThan(scanned, 100, "scanned the wrong folder")
        XCTAssertEqual(offenders, [])
    }
}
