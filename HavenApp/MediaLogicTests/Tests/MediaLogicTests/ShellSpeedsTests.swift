import SwiftUI
import XCTest
@testable import MediaLogic

/// The badges, small menus, voice rooms and setup: named speeds, and nothing
/// that travels, grows or bounces under Reduce Motion.
final class ShellSpeedsTests: XCTestCase {
    private let components = "HavenApp/Views/Components/", groups = "HavenApp/Views/Groups/", setup = "HavenApp/Views/SetupWizard/"

    private var pieces: [String] {
        ["LiveTabBadge", "NewsDot", "EmojiPickerView", "PollCardView", "IconFilterButton", "MediaGridItem",
         "AuthorQuickMenu", "ReactionOverlay", "ReactionTapback", "ZapBurstView"].map { components + $0 + ".swift" }
            + ["GroupVoiceRoomView", "VoiceFaceReactionMark"].map { groups + $0 + ".swift" }
            + ["HavenApp/Views/Music/MiniPlayerBar.swift", "HavenApp-iOS/Shell/BottomTabBar.swift",
               "HavenApp-iOS/Shell/iPhoneTabView.swift", "HavenApp-iOS/Shell/Space/SpacePanelCard.swift",
               "HavenApp/Views/TrustWeb/TrustWebView+MyWeb.swift"]
    }

    private let setupSteps = ["CompleteStep", "IdentityStepView", "ImportNotesStep", "KeyBackupStep", "KeyCopyButton",
                              "KeyIsYouStep", "KeyPasswordStep", "MirrorMediaStep", "PeopleTopicChips",
                              "PushNotificationStep", "ReferrerStep", "RelayConfigStep", "SetupWizardView",
                              "WelcomeStepView", "WizardDesignSystem"]

    func testReduceMotionKeepsThingsInPlace() {
        XCTAssertNil(Motion.moving(Motion.scrollJump, reduced: true))
        XCTAssertEqual(Motion.away(-20, reduced: true), 0)
        XCTAssertEqual(Motion.entrance(Motion.pop, after: 0.8, reduced: true), Motion.fade, "in together")
    }

    func testWithoutItNothingChanges() {
        XCTAssertEqual(Motion.moving(Motion.toggle, reduced: false), Motion.toggle)
        XCTAssertEqual(Motion.away(-20, reduced: false), -20)
        XCTAssertEqual(Motion.entrance(Motion.toggle, after: 0.8, reduced: false), Motion.toggle.delay(0.8))
    }

    func testNoSpeedsOfTheirOwn() throws {
        for path in pieces {
            let source = try MotionBarsSource.read(path)
            for speed in ["(.spring", "(.snappy", "(.bouncy", "(.smooth", "(.ease", "(.linear(", "withAnimation {",
                          ".transition(.move", ".transition(.scale", ".transition(.slide"] {
                XCTAssertFalse(source.contains(speed), "\(path): \(speed)")
            }
        }
    }

    /// Setup keeps its slower, staggered entrances, each with a Reduce Motion path.
    func testSetupStaysInPlaceUnderReduceMotion() throws {
        for step in setupSteps {
            let source = try MotionBarsSource.read(setup + step + ".swift")
            for move in [#"WizardAnimations\.\w+\.delay\("#, #"\.offset\([xy]: \w+ \? 0 : -?\d"#,
                         #"\.scaleEffect\([\w.]+ \? [\d.]+ : [\d.]"#, #"\.transition\(\.(move|scale|slide)"#,
                         #"withAnimation\(WizardAnimations\.(springGentle|springBounce)\)"#] {
                XCTAssertNil(source.range(of: move, options: .regularExpression), "\(step): \(move)")
            }
        }
    }

    /// Clocks that never stop: the wizard's drifting glow, the relay picture,
    /// the saving bar.
    func testEndlessMovesRestUnderReduceMotion() throws {
        for step in ["SetupWizardView", "RelayConfigStep"] {
            let source = try MotionBarsSource.read(setup + step + ".swift")
            XCTAssertEqual(source.components(separatedBy: "TimelineView(.animation(").count,
                           source.components(separatedBy: "paused: Motion.isReduced").count, step)
        }
        let bar = try MotionBarsSource.read(setup + "CopySavingProgress.swift")
        XCTAssertTrue(bar.contains("guard let loop = Motion.moving("))
    }

    /// A zap still shows it went out, without growing or scattering.
    func testAZapStillShowsUnderReduceMotion() throws {
        let burst = try MotionBarsSource.read(components + "ZapBurstView.swift")
        XCTAssertFalse(burst.contains("guard !Motion.isReduced"))
        XCTAssertEqual(burst.components(separatedBy: ".scaleEffect(isStill ? 1 : ").count, 3)
        XCTAssertTrue(burst.contains("ForEach(isStill ? [] : sparks)"))
    }
}
