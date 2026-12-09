import AVFoundation
import CoreGraphics
import XCTest
@testable import MediaLogic

/// A sent photo's or video's dim (group imeta, DM kind 15 dim tag), 2026-12-09.
final class MediaDimTests: XCTestCase {
    func testStringNeedsBothSidesPositive() {
        XCTAssertEqual(MediaDim.string(width: 1080, height: 1920), "1080x1920")
        XCTAssertNil(MediaDim.string(width: nil, height: 1920))
        XCTAssertNil(MediaDim.string(width: 0, height: 1920))
        XCTAssertNil(MediaDim.string(nil))
    }

    func testOrientedAppliesTheTrackRotation() {
        let natural = CGSize(width: 1920, height: 1080)
        XCTAssertTrue(MediaDim.oriented(natural, .identity)! == (1920, 1080))
        XCTAssertTrue(MediaDim.oriented(natural, CGAffineTransform(rotationAngle: .pi / 2))! == (1080, 1920))
        XCTAssertTrue(MediaDim.oriented(natural, CGAffineTransform(rotationAngle: -.pi / 2))! == (1080, 1920))
        XCTAssertNil(MediaDim.oriented(.zero, .identity))
    }

    /// A real portrait phone clip: 320x180 frames with a 90° track transform reads as 180x320.
    func testVideoFileReadsPortraitAfterRotation() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dim-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await Self.writeClip(to: file, width: 320, height: 180,
                                 transform: CGAffineTransform(rotationAngle: .pi / 2))
        let size = await MediaDim.ofVideo(at: file)
        XCTAssertEqual(MediaDim.string(size), "180x320")
        let missing = await MediaDim.ofVideo(at: URL(fileURLWithPath: "/nonexistent.mp4"))
        XCTAssertNil(missing.map(MediaDim.string))
    }

    func testImageHeaderSize() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertEqual(MediaDim.string(MediaDim.ofImage(data as Data)), "40x30")
        XCTAssertNil(MediaDim.ofImage(Data([1, 2, 3])))
    }

    /// The tags the senders put on: a group video's imeta and a DM kind 15's dim tag.
    func testSentTagsCarryTheDim() throws {
        let url = URL(string: "https://blossom.example/abc.mp4")!
        XCTAssertEqual(GroupPhoto.imeta(url: url, mime: "video/mp4", sha256: "ab", byteCount: 9, width: 180, height: 320).last,
                       "dim 180x320")
        let enc = try DMFile.encrypt(Data("clip".utf8))
        XCTAssertTrue(DMFile.tags(enc, mime: "video/mp4", dim: MediaDim.string(width: 180, height: 320))
            .contains(["dim", "180x320"]))
        XCTAssertFalse(DMFile.tags(enc, mime: "video/mp4", dim: nil).contains { $0.first == "dim" })
    }

    private static func writeClip(to url: URL, width: Int, height: Int, transform: CGAffineTransform) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<3 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }
}
