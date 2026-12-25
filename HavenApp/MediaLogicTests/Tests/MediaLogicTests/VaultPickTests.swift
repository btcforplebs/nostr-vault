import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import XCTest
@testable import MediaLogic

/// Files picked from this device's vault: a link others can open, no location,
/// and ticks that stay.
final class VaultPickTests: XCTestCase {
    private let sha = String(repeating: "ab", count: 32)

    func testALinkOnlyThisDeviceCanOpenAlwaysGoesUp() async {
        let link = URL(string: "http://127.0.0.1:3355/\(sha).jpg")!
        let goes = await VaultPick.mustGoUp(link: link) { XCTFail("no need to ask"); return .present }
        XCTAssertTrue(goes)
    }

    func testAServerWithoutTheFileMeansItGoesUp() async {
        let link = URL(string: "https://media.example/\(sha).jpg")!
        for (answer, expected) in [(BlobPresence.absent, true), (.present, false), (.unreachable, false)] {
            let goes = await VaultPick.mustGoUp(link: link) { answer }
            XCTAssertEqual(goes, expected, "\(answer)")
        }
    }

    func testTheServerAskedIsTheOneInTheLink() {
        XCTAssertEqual(VaultPick.server(of: URL(string: "https://media.example/\(sha).jpg")!), "https://media.example")
        XCTAssertEqual(VaultPick.server(of: URL(string: "https://mac.example:8443/files/\(sha)")!), "https://mac.example:8443/files")
    }

    /// The vault's file has no extension, and location removal goes by it.
    func testAPhotoFromTheVaultLosesItsLocation() async throws {
        let blob = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + sha)
        defer { try? FileManager.default.removeItem(at: blob) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(blob as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), [kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        for type in [UTType.jpeg, .image] {
            let copy = try XCTUnwrap(VaultPick.namedCopy(of: blob, type: type))
            XCTAssertTrue(MediaPrivacy.imageHasLocation(try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))))
            let cleaned = await MediaPrivacy.removingLocation(fromFileAt: copy)
            let clean = try XCTUnwrap(cleaned)
            XCTAssertFalse(MediaPrivacy.imageHasLocation(try XCTUnwrap(CGImageSourceCreateWithURL(clean as CFURL, nil))))
            for file in Set([copy, clean]) { try? FileManager.default.removeItem(at: file) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: blob.path), "the vault keeps its file")
    }

    func testTheCopyIsNamedForItsType() throws {
        let blob = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to: blob)
        defer { try? FileManager.default.removeItem(at: blob) }
        for (type, ext) in [(UTType.mpeg4Movie, "mp4"), (.movie, "mov"), (.png, "png")] {
            let copy = try XCTUnwrap(VaultPick.namedCopy(of: blob, type: type))
            XCTAssertEqual(copy.pathExtension, ext)
            try FileManager.default.removeItem(at: copy)
        }
        XCTAssertNil(VaultPick.namedCopy(of: blob.appendingPathExtension("gone"), type: .png))
    }

    // MARK: Ticks

    private struct Item { var id = UUID(); let url: URL }
    private func item(_ n: Int) -> Item { Item(url: URL(string: "https://media.example/\(n)")!) }

    func testTicksStayWhenTheListLoadsAgain() {
        var picked = PickedInOrder(by: \Item.url)
        picked.tap(item(1), max: 3)
        picked.tap(item(2), max: 3)
        // The same files, listed again with new ids.
        XCTAssertEqual(picked.position(of: item(1)), 1)
        XCTAssertEqual(picked.position(of: item(2)), 2)
        picked.tap(item(1), max: 3)
        XCTAssertEqual(picked.items.count, 1, "a second tap takes it off, not a duplicate")
        XCTAssertEqual(picked.position(of: item(2)), 1)
    }

    func testNoMoreThanTheRoomLeft() {
        var picked = PickedInOrder(by: \Item.url)
        for n in 1...5 { picked.tap(item(n), max: 3) }
        XCTAssertEqual(picked.items.count, 3)
    }

    /// The list itself is built in a view, so these two are read from the source.
    func testTheListWaitsForTheVaultAndLeavesOutSavedEmoji() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let list = try String(contentsOf: app.appendingPathComponent("Views/Compose/ComposeView+RelayMedia.swift"), encoding: .utf8)
        XCTAssertTrue(list.contains("guard await relayManager.ensureRelayReady() else { return [] }"))
        XCTAssertTrue(list.contains("emoji.contains(hash) { return nil }"))
        for file in ["Views/Compose/ComposeView+RelayMedia.swift", "Views/Components/ChatAttachMenu.swift", "Views/Live/LiveChatAttachMenu.swift"] {
            let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("!relay.isBooting"), file)
            XCTAssertFalse(text.contains("!relayManager.isBooting"), file)
        }
    }

    /// A QuickTime video that doesn't start by naming its kind, as older ones don't.
    private func unnamedVideo() async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent("m.mov")
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+01.5000+002.5000/" as NSString
        writer.metadata = [place]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for n in 0..<3 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(frames.pixelBufferPool), &buffer)
            XCTAssertTrue(frames.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        var data = try Data(contentsOf: movie)
        XCTAssertEqual(String(decoding: data[4..<8], as: UTF8.self), "ftyp")
        data.replaceSubrange(4..<8, with: Data("free".utf8))
        let blob = folder.appendingPathComponent(sha)
        try data.write(to: blob)
        return blob
    }

    func testAVideoTheVaultDoesNotKnowLosesItsLocationToo() async throws {
        let blob = try await unnamedVideo()
        // What the picker calls a file listed under Other.
        let type = await VaultPick.contentType(of: blob, listed: .image)
        XCTAssertTrue(type.conforms(to: .movie), "\(type)")
        let copy = try XCTUnwrap(VaultPick.namedCopy(of: blob, type: type))
        defer { try? FileManager.default.removeItem(at: copy) }
        let before = await MediaPrivacy.videoHasLocation(AVURLAsset(url: copy))
        XCTAssertEqual(before, true)
        let cleaned = await MediaPrivacy.removingLocation(fromFileAt: copy)
        let clean = try XCTUnwrap(cleaned)
        defer { try? FileManager.default.removeItem(at: clean) }
        let after = await MediaPrivacy.videoHasLocation(AVURLAsset(url: clean))
        XCTAssertEqual(after, false)
    }

    func testWhatIsInTheFileDecidesItsKind() async throws {
        let blob = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: blob) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(blob as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let photo = await VaultPick.contentType(of: blob, listed: .quickTimeMovie)
        XCTAssertEqual(photo, .png)
        try Data("just some text".utf8).write(to: blob)
        let other = await VaultPick.contentType(of: blob, listed: .image)
        XCTAssertEqual(other, .image)
        let song = await VaultPick.contentType(of: blob, listed: .mp3)
        XCTAssertEqual(song, .mp3)
    }

    /// The vault always has a file picked from it, which counted as "already
    /// public somewhere", so taking the photo out again deleted nothing.
    func testAVaultPhotoTakenOutOfTheNoteIsDeleted() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let delete = try String(contentsOf: app.appendingPathComponent("Services/Blossom/BlossomService+Delete.swift"), encoding: .utf8)
        XCTAssertTrue(delete.contains("let vault = fromVault ? [] : [await localBlossomURL()]"))
        XCTAssertTrue(delete.contains("for server in vault + outside {"))
        let uploads = try String(contentsOf: app.appendingPathComponent("Views/Compose/ComposeView+Uploads.swift"), encoding: .utf8)
        XCTAssertTrue(uploads.contains("serversLackingBlob(sha256: hash, fromVault: vaultCopy != nil)"))
        XCTAssertTrue(uploads.contains("await VaultPick.contentType(of: blob, listed: attachment.type)"))
        // Only the outside servers are asked, and one that has it still blocks the delete.
        XCTAssertTrue(UploadDeleteRule.isFresh(statuses: [404, 404]))
        XCTAssertFalse(UploadDeleteRule.isFresh(statuses: [200, 404]))
    }
}
