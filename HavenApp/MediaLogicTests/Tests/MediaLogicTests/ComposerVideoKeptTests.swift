import XCTest

/// A picked video survives a failed signing. Post used to delete its file
/// before the note was signed, so posting again from another account (which
/// uploads it afresh, `UploadSigner`) said "Failed to read video file for upload."
final class ComposerVideoKeptTests: XCTestCase {
    func testPostingNeverDeletesThePickedFiles() throws {
        let post = try AppSource.read("Views/Compose/ComposeView+Posting.swift")
        XCTAssertFalse(post.contains("cleanupAttachmentTempFiles"))
        XCTAssertFalse(post.contains("removeItem(at:"))
    }

    func testClosingTheComposerStillDeletesThem() throws {
        let closed = try AppSource.part(of: "Views/Compose/ComposeView.swift", from: ".onDisappear {", to: "\n            }\n")
        XCTAssertTrue(closed.contains("cleanupAttachmentTempFiles()"))
    }
}
