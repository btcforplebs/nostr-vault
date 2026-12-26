import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MediaLogic

/// Photos and videos shared into the app: their names, their location, the
/// uploads that get cut off, and Discard on a share card.
@MainActor
final class SharedFilesTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: Names

    func testANameWithADotGetsItsRealExtension() {
        func name(_ n: String, video: Bool = false, _ ext: String) -> String {
            NVShareInbox.fileName(n, isVideo: video, realExtension: ext)
        }
        XCTAssertEqual(name("2026-12-22 10.15.32", "jpeg"), "2026-12-22 10.15.32.jpeg")
        XCTAssertEqual(name("Trip to St. Louis", "heic"), "Trip to St. Louis.heic")
        XCTAssertEqual(name("photo", "jpeg"), "photo.jpeg")
        XCTAssertEqual(name("IMG_1.HEIC", "heic"), "IMG_1.HEIC")
        XCTAssertEqual(name("clip.mov", video: true, "mov"), "clip.mov")
        XCTAssertEqual(name("clip.jpg", video: true, "mov"), "clip.jpg.mov")
    }

    // MARK: Location

    private func photoWithLocation(_ file: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 2.5, kCGImagePropertyGPSLongitudeRef: "E"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testAPhotoLosesItsLocationWhateverItIsCalled() async throws {
        for name in ["photo.jpg", "2026-12-22 10.15.32", "photo"] {
            let file = folder.appendingPathComponent(name)
            try photoWithLocation(file)
            XCTAssertTrue(MediaPrivacy.imageHasLocation(try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))))
            let cleaned = await MediaPrivacy.removingLocation(fromFileAt: file)
            let clean = try XCTUnwrap(cleaned, name)
            XCTAssertFalse(MediaPrivacy.imageHasLocation(try XCTUnwrap(CGImageSourceCreateWithURL(clean as CFURL, nil))), name)
            if clean != file { try? FileManager.default.removeItem(at: clean) }
        }
    }

    func testAnUnnamedFileThatIsNotMediaGoesAsItIs() async throws {
        let file = folder.appendingPathComponent("notes.32")
        try Data("just text".utf8).write(to: file)
        let same = await MediaPrivacy.removingLocation(fromFileAt: file)
        XCTAssertEqual(same, file)
    }

    // MARK: Uploads cut off

    private func share(_ name: String, into place: URL) -> [URL] {
        let file = place.appendingPathComponent(name)
        try? Data("video".utf8).write(to: file)
        return [file]
    }

    func testAnUploadCutOffIsTriedAgainOnTheNextRun() {
        let place = folder.appendingPathComponent("claims", isDirectory: true)
        let first = SharedUploads(folder: place)
        XCTAssertEqual(first.next { self.share("big.mov", into: $0) }.map(\.lastPathComponent), ["big.mov"])
        XCTAssertEqual(first.next { _ in [] }, [], "already going up")
        // iOS closed the app before it was stored.
        let second = SharedUploads(folder: place)
        let again = second.next { _ in [] }
        XCTAssertEqual(again.map(\.lastPathComponent), ["big.mov"])
        again.forEach(second.stored)
        XCTAssertEqual(SharedUploads(folder: place).next { _ in [] }, [])
    }

    func testAFileThatNeverGoesUpIsLetGoAfterAWeek() {
        let place = folder.appendingPathComponent("claims", isDirectory: true)
        _ = SharedUploads(folder: place).next { self.share("odd.mov", into: $0) }
        let later = Date().addingTimeInterval(SharedUploads.keepFor + 60)
        XCTAssertEqual(SharedUploads(folder: place).next(now: later) { _ in [] }, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.appendingPathComponent("odd.mov").path))
    }

    func testOnlyItsOwnFilesAreRemoved() throws {
        let mine = folder.appendingPathComponent("holiday.mov")
        try Data("x".utf8).write(to: mine)
        SharedUploads(folder: folder.appendingPathComponent("claims")).stored(mine)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mine.path))
    }

    // MARK: Discard

    func testDiscardStopsAPostThatIsStillBeingSigned() async throws {
        let work = ShareCardWork { _, _ in }
        var sent: [String] = []
        for id in ["kept", "discarded"] {
            work.start(id) {
                try? await Task.sleep(nanoseconds: 30_000_000) // signing
                guard !Task.isCancelled else { return }
                sent.append(id)
            }
        }
        await Task.yield()
        work.stop("discarded")
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(sent, ["kept"])
    }

    private let fresh = UploadDeleteRule.FreshUpload(servers: ["https://a"], signer: "me")

    func testDiscardTakesBackWhatWentUpOnceTheUploadHasStopped() async throws {
        var ended = false, deleted: [String] = []
        let work = ShareCardWork { sha256, _ in
            XCTAssertTrue(ended, "deleted while the card was still uploading")
            deleted.append(sha256)
        }
        work.start("card") { [fresh] in
            work.uploading("card", sha256: "one", fresh: fresh)
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            XCTAssertTrue(Task.isCancelled)
            ended = true
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        await work.stop("card").value
        XCTAssertEqual(deleted, ["one"])
        await work.stop("card").value
        XCTAssertEqual(deleted, ["one"], "asked for twice")
    }

    func testAPostedOrSharedPhotoIsNotTakenBack() async {
        var deleted: [String] = []
        let inUse = BlobsInUse()
        let work = ShareCardWork(inUse: inUse) { sha256, _ in deleted.append(sha256) }
        await inUse.claim("one", by: work.use("posted"))
        work.uploading("posted", sha256: "one", fresh: fresh)
        work.posted("posted")
        await work.stop("posted").value
        XCTAssertTrue(inUse.isUsed("one"), "the post shows it")
        // The same photo on another card that is still going out.
        for card in ["first", "second"] {
            await inUse.claim("two", by: work.use(card))
            work.uploading(card, sha256: "two", fresh: fresh)
        }
        await work.stop("first").value
        XCTAssertEqual(deleted, [])
        await work.stop("second").value
        XCTAssertEqual(deleted, ["two"])
    }

    /// The card's post couldn't be signed and the card was swiped away; the
    /// photo then went out from the composer or another card.
    func testAPhotoPostedElsewhereStaysWhenTheCardIsDiscarded() async {
        var deleted: [String] = []
        let inUse = BlobsInUse()
        let work = ShareCardWork(inUse: inUse) { sha256, _ in deleted.append(sha256) }
        for (photo, elsewhere) in [("one", UUID()), ("two", work.use("other card"))] {
            await inUse.claim(photo, by: work.use(photo))
            work.uploading(photo, sha256: photo, fresh: fresh)
            // Already on the servers there, so not reported as fresh.
            await inUse.claim(photo, by: elsewhere)
        }
        work.posted("other card")
        for card in ["one", "two"] { await work.stop(card).value }
        XCTAssertEqual(deleted, [])
    }

    func testAShareCardReportsWhatItUploads() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services")
        let handler = try String(contentsOf: app.appendingPathComponent("SharePortal/Handlers/MediaPostShareHandler.swift"), encoding: .utf8)
        XCTAssertTrue(handler.contains("SharePortalInbox.shared.work.uploading(card, sha256: sha256, fresh: fresh)"))
        XCTAssertTrue(handler.contains("use: SharePortalInbox.shared.work.use(card)"))
        XCTAssertTrue(handler.contains("lockedTo: lock)\n        SharePortalInbox.shared.work.posted(intent.id)"))
        let inbox = try String(contentsOf: app.appendingPathComponent("SharePortal/SharePortalInbox.swift"), encoding: .utf8)
        XCTAssertTrue(inbox.contains(".takeBack(sha256: sha256, servers: servers)"))
    }
}
