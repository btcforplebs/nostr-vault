import SwiftUI
import XCTest
@testable import MediaLogic

/// The app's own speeds are the named ones in `Motion`, and with Reduce
/// Motion on nothing travels, grows or bounces.
final class MotionSpeedsTests: XCTestCase {
    func testUnderReduceMotionThingsAreInPlaceAtOnce() {
        XCTAssertNil(Motion.moving(Motion.scrollJump, reduced: true))
        XCTAssertEqual(Motion.away(20, reduced: true), 0)
        XCTAssertEqual(Motion.scale(0.9, reduced: true), 1)
        XCTAssertEqual(Motion.entrance(Motion.pop, after: 0.4, reduced: true), Motion.fade, "in together")
    }

    func testOtherwiseTheyMove() {
        XCTAssertEqual(Motion.moving(Motion.toggle, reduced: false), Motion.toggle)
        XCTAssertEqual(Motion.away(20, reduced: false), 20)
        XCTAssertEqual(Motion.scale(0.9, reduced: false), 0.9)
        XCTAssertEqual(Motion.entrance(Motion.toggle, after: 0.4, reduced: false), Motion.toggle.delay(0.4))
    }

    /// Speeds that follow a finger, a clock or an upload stay their own.
    private let own = [
        "Views/MediaViewer/FeedMediaViewer.swift": ".interpolatingSpring(stiffness: 260, damping: 26, initialVelocity: release)",
        "Views/Compose/AttachmentUploadBadge.swift": ".animation(.linear(duration: 0.2), value: progress)",
        "Views/Tutorials/FillYourFeedOverlay.swift": ".timingCurve(0.5, 0, 0.3, 1, duration: 0.9)",
    ]
    /// In another open PR.
    private let elsewhere = ["TrustWebView.swift", "TrustWebView+MyWeb.swift"]

    func testTheseScreensUseTheNamedSpeeds() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        var paths = ["App/HavenApp.swift", "Views/EventBroadcastSheet.swift", "Views/GifPickerSheet.swift", "Views/LogsView.swift",
                     "Views/TrustPathCard.swift", "Views/Live/LiveStreamPlayerView.swift", "Views/Live/LiveStreamPlayerView+Extras.swift"]
        for folder in ["Tutorials", "Compose", "Vault", "Dashboard", "Profile", "TrustWeb", "VideoPlayer", "MediaViewer", "ByPerson"] {
            let root = app.appendingPathComponent("Views/\(folder)")
            let files = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path)).compactMap { $0 as? String }
            paths += files.filter { $0.hasSuffix(".swift") }.map { "Views/\(folder)/\($0)" }
        }
        XCTAssertGreaterThan(paths.count, 100)
        let raw = [#"[ (]\.(spring|snappy|bouncy|smooth|interactiveSpring|interpolatingSpring|timingCurve)\("#,
                   #"\.(easeIn|easeOut|easeInOut|linear)(\(duration|[,)])"#, #"withAnimation \{"#,
                   #"\.transition\(\.(move|scale|slide|push|asymmetric|opacity\.combined)"#,
                   #"withAnimation\(Motion\.\w+\) \{ proxy\.scrollTo"#]
        for path in paths where !elsewhere.contains(where: path.hasSuffix) {
            var source = try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
            if let line = own[path] {
                XCTAssertTrue(source.contains(line), "\(path) no longer has \(line)")
                source = source.replacingOccurrences(of: line, with: "")
            }
            for line in source.components(separatedBy: "\n") where !line.contains("progressViewStyle") {
                for pattern in raw where line.range(of: pattern, options: .regularExpression) != nil {
                    XCTFail("\(path): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }
}
