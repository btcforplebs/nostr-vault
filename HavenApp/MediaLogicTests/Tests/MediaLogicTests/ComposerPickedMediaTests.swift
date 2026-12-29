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

    /// Media servers: one quick, one that takes a while and stops if told to.
    private actor Servers {
        private(set) var holding: Set<String> = []
        func put(_ name: String) { holding.insert(name) }
        func delete(_ names: [String]) { holding.subtract(names) }
    }

    private func jobs(_ servers: Servers, _ times: [(String, Int)] = [("quick", 20), ("slow", 250)]) -> [@Sendable () async -> String?] {
        times.map { name, ms in
            {
                guard (try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)) != nil else { return nil }
                await servers.put(name)
                return name
            }
        }
    }

    func testDiscardDuringAnUploadLeavesNoCopy() async throws {
        // Long enough that nothing lands before the cancel, however busy the Mac is.
        let servers = Servers(), jobs = jobs(servers, [("quick", 4000), ("slow", 4500)]), blob = UUID().uuidString
        let upload = Task { await RunningUploads.shared.track(blob) { await FirstAnswer.first(jobs, running: $0) } }
        try await Task.sleep(nanoseconds: 5_000_000)
        upload.cancel()
        let link = await upload.value
        XCTAssertNil(link)
        await RunningUploads.shared.stop(blob)
        let left = await servers.holding
        XCTAssertEqual(left, [])
    }

    func testDiscardAfterTheFirstServerAnsweredStopsTheSlowerOne() async throws {
        let servers = Servers(), jobs = jobs(servers), blob = UUID().uuidString
        let link = await RunningUploads.shared.track(blob) { await FirstAnswer.first(jobs, running: $0) }
        XCTAssertEqual(link, "quick")
        await RunningUploads.shared.stop(blob)
        await servers.delete(["quick", "slow"])
        try await Task.sleep(nanoseconds: 350_000_000)
        let left = await servers.holding
        XCTAssertEqual(left, [], "the slower server got it after the delete")
    }

    func testTheDeleteWaitsForAServerThatCannotBeStopped() async {
        let servers = Servers(), blob = UUID().uuidString
        _ = await RunningUploads.shared.track(blob) { group in
            await FirstAnswer.first([{ "quick" }, {
                await Task.detached { try? await Task.sleep(nanoseconds: 100_000_000) }.value
                await servers.put("slow")
                return "slow"
            }], running: group)
        }
        await RunningUploads.shared.stop(blob)
        let there = await servers.holding
        XCTAssertEqual(there, ["slow"], "all of it has landed before the delete goes out")
        await RunningUploads.shared.stop(blob)
    }

    func testCancelAfterPostTakesThePhotosBack() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        func code(_ path: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8).split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }.joined(separator: " ")
        }
        // Only a note that was handed on keeps its photos up, and a cancelled one never is.
        let posting = try code("Views/Compose/ComposeView+Posting.swift")
        XCTAssertEqual(posting.components(separatedBy: "note.handedOff = true").count - 1, 2)
        XCTAssertTrue(posting.contains("note.handedOff = true MediaPostQueue.shared.enqueue(queued)"))
        XCTAssertTrue(posting.contains("note.handedOff = true PendingPostManager.shared.startPost("))
        XCTAssertTrue(posting.contains("await MainActor.run { guard !note.cancelled else {"))
        let uploads = try code("Views/Compose/ComposeView+Uploads.swift")
        XCTAssertTrue(uploads.contains("handedOff: note.handedOff"))
        XCTAssertTrue(uploads.contains("await service.takeBack(sha256: sha256, servers: servers)"))
        let delete = try code("Services/Blossom/BlossomService+Delete.swift")
        XCTAssertTrue(delete.contains("await RunningUploads.shared.stop(sha256) } guard stopped != nil else { return MirrorDeleteResult() } let report = await deleteFromMirrorsReport("))
        XCTAssertTrue(try code("Services/Blossom/BlossomService+Mirroring.swift").contains("RunningUploads.shared.track(sha256) { group in"))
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
