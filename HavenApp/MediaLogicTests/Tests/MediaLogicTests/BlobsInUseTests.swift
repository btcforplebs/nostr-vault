import XCTest
@testable import MediaLogic

/// The same picture in two places is one file on the media servers: taking it
/// back for one never deletes it for the other.
final class BlobsInUseTests: XCTestCase {
    private let blob = "photo"

    /// One media server.
    private actor Server {
        private(set) var has = true
        func delete() { has = false }
        func put() { has = true }
    }

    func testANewNoteKeepsAPhotoStillWaitingToBeDeleted() async {
        let inUse = BlobsInUse(), server = Server(), first = UUID(), second = UUID()
        await inUse.claim(blob, by: first)
        inUse.release(first)
        // The delete is waiting for a signature; the photo is picked again.
        await inUse.claim(blob, by: second)
        let sent: Void? = await inUse.ifUnused(blob) { await server.delete() }
        XCTAssertNil(sent)
        let kept = await server.has
        XCTAssertTrue(kept)
        // Taken out of that note as well: now it may go.
        inUse.release(second)
        let last: Void? = await inUse.ifUnused(blob) { await server.delete() }
        XCTAssertNotNil(last)
        let there = await server.has
        XCTAssertFalse(there)
    }

    func testANewUseWaitsForADeleteOnItsWay() async {
        let inUse = BlobsInUse(), server = Server()
        let asked = expectation(description: "the delete is on its way")
        let deleting = Task { [blob] in
            await inUse.ifUnused(blob) {
                asked.fulfill()
                try? await Task.sleep(nanoseconds: 100_000_000)
                await server.delete()
            }
        }
        await fulfillment(of: [asked], timeout: 5)
        await inUse.claim(blob, by: UUID())
        // What the server says from here on still holds, so it goes up again.
        let there = await server.has
        XCTAssertFalse(there, "the note would link a photo about to go")
        _ = await deleting.value
        await server.put()
        let again: Void? = await inUse.ifUnused(blob) { await server.delete() }
        XCTAssertNil(again)
    }

    func testOnePhotoInUseDoesNotHoldBackAnother() async {
        let inUse = BlobsInUse(), use = UUID()
        await inUse.claim("one", by: use)
        await inUse.claim("two", by: use)
        await inUse.claim("two", by: UUID())
        let other: Void? = await inUse.ifUnused("three") {}
        XCTAssertNotNil(other)
        inUse.release(use)
        XCTAssertFalse(inUse.isUsed("one"))
        XCTAssertTrue(inUse.isUsed("two"), "still posted somewhere")
    }

    func testAFailedDeleteDoesNotBlockThePhoto() async {
        let inUse = BlobsInUse()
        do {
            _ = try await inUse.ifUnused(blob) { throw URLError(.timedOut) }
            XCTFail("the error is passed on")
        } catch {}
        await inUse.claim(blob, by: UUID())
        XCTAssertTrue(inUse.isUsed(blob))
    }

    /// Every way a photo gets to a media server marks it, and the take-back
    /// asks before each server. Read from the source.
    func testUploadsMarkThePhotoAndTheTakeBackAsks() throws {
        let delete = try source("Services/Blossom/BlossomService+Delete.swift")
        XCTAssertTrue(delete.contains("let stopped: Void? = await BlobsInUse.shared.ifUnused(sha256) {"))
        XCTAssertTrue(delete.contains("onlyServers: servers, onlyIfUnused: true)"))
        XCTAssertTrue(delete.contains("try await BlobsInUse.shared.ifUnused(sha256, send)"))
        let up = try source("Services/Blossom/BlossomService+Mirroring.swift")
        XCTAssertEqual(up.components(separatedBy: "await BlobsInUse.shared.claim(sha256, by: ").count - 1, 3)
        XCTAssertTrue(try source("Services/Blossom/BlossomService+CopyStored.swift").contains("await BlobsInUse.shared.claim(sha256, by: UUID())"))
        XCTAssertEqual(up.components(separatedBy: "authBase64: auth, use: use, copies: copies, progress: progress)").count - 1, 2)
        XCTAssertTrue(try source("Services/Blossom/BlossomService+LocalUpload.swift").contains("await BlobsInUse.shared.claim(sha256, by: UUID())"))
        XCTAssertTrue(try source("Models/ChatHostedMedia.swift").contains("await BlobsInUse.shared.claim(sha256, by: UUID())"))
        let composer = try source("Views/Compose/ComposeView+Uploads.swift")
        XCTAssertEqual(composer.components(separatedBy: "await BlobsInUse.shared.claim(hash, by: id)\n            freshServers = await").count - 1, 2,
                       "marked before the servers are asked")
        XCTAssertTrue(composer.contains("if !note.handedOff { BlobsInUse.shared.release(id) }"))
        XCTAssertTrue(composer.contains("note.remove(id)\n        letGo(id)\n"), "let go before the delete is asked for")
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
