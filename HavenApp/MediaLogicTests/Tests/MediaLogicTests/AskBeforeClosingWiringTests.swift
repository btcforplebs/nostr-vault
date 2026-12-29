import XCTest

/// Cancel, Back and a swipe down ask before a filled-in form is dropped. The
/// forms can't be built here, so this pins how each one is wired.
final class AskBeforeClosingWiringTests: XCTestCase {
    func testEveryFormAsksOnCancelAndOnASwipe() throws {
        for (form, leave) in [
            ("Views/MarketplaceSellView.swift", "$leaving.leave(changed: changed, onDismiss)"),
            ("Views/DivineComposeView.swift", "$leaving.leave(changed: changed, close)"),
            ("Views/Audio/Publish/AudioPublishSheet.swift", "$leaving.leave(changed: hasWork, go)"),
            ("Views/Compose/Meme/MemeEditorView.swift", "leaving = DiscardQuestion { goBack() }"),
        ] {
            let source = try AppSource.read(form)
            XCTAssertTrue(source.contains(leave), "\(form): Cancel or Back")
            XCTAssertTrue(source.contains(".asksBeforeClosing($leaving,"), "\(form): swipe")
            XCTAssertFalse(source.contains(".interactiveDismissDisabled("), "\(form): a swipe is held without a word")
        }
    }

    func testANewShowInTheAudioSheetCountsAsWork() throws {
        let show = try AppSource.read("Views/Podcasts/Publish/PodcastShowEditorView.swift")
        XCTAssertTrue(show.contains(".preference(key: UnsentAudioWork.self, value: hasWork)"))
        XCTAssertTrue(show.contains("$leaving.leave(changed: hasWork, onBack)"))
    }
}
