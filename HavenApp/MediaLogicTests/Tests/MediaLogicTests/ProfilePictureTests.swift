import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MediaLogic

/// Animated and see-through profile pictures became flat JPEGs.
final class ProfilePictureTests: XCTestCase {
    func testAnAnimatedPictureStaysByteForByte() throws {
        for type in [UTType.gif, .png] {
            let moving = try file(type, frames: 3)
            XCTAssertEqual(ProfilePicture.keptAsPicked(moving), moving, type.identifier)
        }
    }

    func testASeeThroughPictureStaysByteForByte() throws {
        let logo = try file(.png, seeThrough: true)
        XCTAssertEqual(ProfilePicture.keptAsPicked(logo), logo)
    }

    /// Other apps don't draw these, so they get a PNG, still see-through.
    func testASeeThroughPictureOthersCantDrawBecomesAPNG() throws {
        let kept = try XCTUnwrap(ProfilePicture.keptAsPicked(file(.tiff, seeThrough: true), maxPixel: 16))
        XCTAssertEqual(ProfilePicture.mimeType(of: kept), "image/png")
        XCTAssertEqual(ProfilePicture.keptAsPicked(kept), kept, "it is still see-through")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(kept as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 16)
    }

    func testAnOrdinaryPictureIsMadeSmallerAsBefore() throws {
        XCTAssertNil(ProfilePicture.keptAsPicked(try file(.jpeg)))
        XCTAssertNil(ProfilePicture.keptAsPicked(try file(.gif)), "a GIF that doesn't move")
        XCTAssertNil(ProfilePicture.keptAsPicked(try file(.png, alphaChannel: true)), "a screenshot: alpha, nothing see-through")
        XCTAssertNil(ProfilePicture.keptAsPicked(try file(.tiff, frames: 2)), "pages, not an animation")
        XCTAssertNil(ProfilePicture.keptAsPicked(Data("no picture".utf8)))
    }

    func testTheUploadSaysWhatItIs() throws {
        XCTAssertEqual(ProfilePicture.mimeType(of: try file(.gif)), "image/gif")
        XCTAssertEqual(ProfilePicture.mimeType(of: try file(.png)), "image/png")
        XCTAssertEqual(ProfilePicture.mimeType(of: try file(.jpeg)), "image/jpeg")
    }

    func testEditProfileAndSetupUseIt() throws {
        XCTAssertTrue(try source("Views/Profile/ProfileEditView.swift")
            .contains("? ProfilePicture.keptAsPicked(raw) ?? ProfileEditView.jpeg(raw, longEdge: 1024)"))
        XCTAssertTrue(try source("Views/SetupWizard/EditProfileStep.swift")
            .contains("ProfilePicture.keptAsPicked($0) ?? Self.profileJPEG(from: $0)"))
        for path in ["Views/Profile/ProfileEditView.swift", "Views/SetupWizard/SetupWizardView.swift"] {
            let src = try source(path)
            XCTAssertTrue(src.contains("data: photo, mimeType: ProfilePicture.mimeType(of: photo),"), path)
            XCTAssertFalse(src.contains("\"image/jpeg\""), path)
        }
    }

    // MARK: Helpers

    private func file(_ type: UTType, frames: Int = 1, seeThrough: Bool = false, alphaChannel: Bool = false) throws -> Data {
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            let alpha: CGImageAlphaInfo = seeThrough || alphaChannel ? .premultipliedLast : .noneSkipLast
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue))
            context.setFillColor(CGColor(red: CGFloat(frame) / 3, green: 0.5, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: seeThrough ? 40 : 64, height: 64))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
