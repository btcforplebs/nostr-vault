import XCTest
@testable import MediaLogic

/// V-A14: the Vault tab's small accessibility and display items
/// (RESEARCH/NV_APPLE_VAULT_TAB_REVIEW_2026_11_27.md §14).
final class VaultSmallsTests: XCTestCase {
    // MARK: "Loading your vault…" only on the first fetch

    func testLoadingShowsWhileBootingAndUntilFirstBuild() {
        XCTAssertTrue(VaultLoadingRule.showsLoading(isBooting: true, hasLoadedOnce: true, isFetching: false, fetchSettledOnce: true))
        XCTAssertTrue(VaultLoadingRule.showsLoading(isBooting: false, hasLoadedOnce: false, isFetching: false, fetchSettledOnce: true))
    }

    func testFirstFetchStillShowsLoading() {
        // The store built an empty list before the relays answered.
        XCTAssertTrue(VaultLoadingRule.showsLoading(isBooting: false, hasLoadedOnce: true, isFetching: true, fetchSettledOnce: false))
    }

    func testLaterFetchesLeaveTheEmptyStateAlone() {
        XCTAssertFalse(VaultLoadingRule.showsLoading(isBooting: false, hasLoadedOnce: true, isFetching: true, fetchSettledOnce: true))
        XCTAssertFalse(VaultLoadingRule.showsLoading(isBooting: false, hasLoadedOnce: true, isFetching: false, fetchSettledOnce: true))
    }

    func testVaultAndNotesUseTheRule() throws {
        let activity = try source("HavenApp/Views/Vault/VaultActivityList.swift")
        XCTAssertTrue(activity.contains("VaultLoadingRule.showsLoading(isBooting: relayManager.isBooting, hasLoadedOnce: activityHasLoadedOnce,"))
        XCTAssertFalse(activity.contains(": nostrService.isFetching || relayManager.isBooting || !activityHasLoadedOnce"))
        let notes = try source("HavenApp/Views/Vault/VaultModeLists.swift")
        XCTAssertTrue(notes.contains("VaultLoadingRule.showsLoading(isBooting: relayManager.isBooting, hasLoadedOnce: notesHasLoadedOnce,"))
        XCTAssertFalse(notes.contains("nostrService.isFetching || relayManager.isBooting || !notesHasLoadedOnce"))
        // Set when a fetch ends, in both bodies; cleared on an account switch.
        XCTAssertTrue(try source("HavenApp/Views/Vault/VaultView.swift").contains("if !fetching { vaultFetchSettled = true }"))
        XCTAssertTrue(try source("HavenApp/Views/Vault/VaultView+Content.swift").contains("if !fetching { vaultFetchSettled = true }"))
        XCTAssertTrue(try source("HavenApp/Views/Vault/VaultView+ListSwap.swift").contains("vaultFetchSettled = false"))
    }

    // MARK: Accessibility

    func testFollowerRowIsAButton() throws {
        let src = try source("HavenApp/Views/Vault/VaultFollowers.swift")
        XCTAssertTrue(src.contains(".onTapGesture { showingProfilePubkey = entry.pubkey }\n                        // A tap opens their profile: say it is a button (V-A14).\n                        .accessibilityAddTraits(.isButton)"))
    }

    func testThumbnailsOpenWithVoiceOver() throws {
        let src = try source("HavenApp/Views/Vault/VaultActivityThumbnails.swift")
        // Pictures only: a video or YouTube thumbnail opens the post with the row.
        XCTAssertTrue(src.contains("Button(pictures.count == 1 ? \"Open picture\" : \"Open pictures\") { onTap?(first, pictures) }"))
        XCTAssertTrue(src.contains("if let first = pictures.first {"))
    }

    func testMacMoreMenusAreLabeled() throws {
        let src = try source("HavenApp/Views/Vault/VaultToolbar.swift")
        // The iOS ··· had a label; the Mac's Notes and Followers ··· had only a tooltip.
        XCTAssertEqual(src.components(separatedBy: ".accessibilityLabel(\"More filters\")").count - 1, 3)
        XCTAssertEqual(src.components(separatedBy: ".help(\"More filters\")\n            .accessibilityLabel(\"More filters\")").count - 1, 2)
    }

    /// A 44 pt tap target on iOS; the drawn bar stays 36 pt (Tidy: a visible
    /// change to the bar is Logen's call, the a11y goal is the tap target).
    func testFilterButtonsAre44PointsTallOnIOS() throws {
        let src = try source("HavenApp/Views/Components/IconFilterButton.swift")
        XCTAssertTrue(src.contains("static let minHeight: CGFloat = 36\n"), "drawn height unchanged")
        XCTAssertTrue(src.contains("#if os(iOS)\n    static let tapHeight: CGFloat = 44"))
        XCTAssertTrue(src.contains(".frame(minWidth: width, minHeight: IconFilterButton.minHeight)"))
        XCTAssertTrue(src.contains(".padding(.vertical, IconFilterButton.tapSlop)\n            .contentShape(Rectangle())\n            .padding(.vertical, -IconFilterButton.tapSlop)"),
                      "tap area grown, layout taken back")
    }

    // MARK: Display

    func testCustomEmojiReactionsDrawTheirImageInNoteRows() throws {
        let bar = try source("HavenApp/Views/Vault/NoteRow+EngagementBar.swift")
        XCTAssertFalse(bar.contains("Text(reactionEmojiSummary(uniqueReactors.map(\\.emoji), limit: 2))"))
        XCTAssertTrue(bar.contains("customShortcodes: Set((reactionEmojis ?? [:]).keys)"))
        XCTAssertTrue(bar.contains("emojis: reactionEmojis ?? [:], images: reactionEmojiImages)"))
        let data = try source("HavenApp/Views/Vault/VaultDataProcessing.swift")
        XCTAssertEqual(data.components(separatedBy: "CustomEmoji.forReaction(content: event.content, tags: event.tags)").count - 1, 2,
                       "Notes and Likes both collect them")
        XCTAssertEqual(data.components(separatedBy: "self.reactionEmojiMap = finalRxEmojis").count - 1, 2)
        let lists = try source("HavenApp/Views/Vault/VaultModeLists.swift")
        XCTAssertEqual(lists.components(separatedBy: "reactionEmojiMap[event.id]").count - 1, 2)
        // The summary keeps a known shortcode as written, which compose then draws.
        XCTAssertEqual(reactionEmojiSummaryProbe, ":party:")
    }

    // MARK: Emoji page

    func testRemovingAFoundSetAsksFirst() throws {
        let src = try source("HavenApp/Views/Vault/EmojiVaultView.swift")
        XCTAssertTrue(src.contains("if isListed { removingFound = found; return }"))
        XCTAssertFalse(src.contains("Task { _ = await store.setListed(address, on: !isListed) }"))
        XCTAssertTrue(src.contains("Task { _ = await store.setListed(found.set.address, on: false) }"))
    }

    private var reactionEmojiSummaryProbe: String? {
        CustomEmoji.shownShortcode(":party:", known: ["party"])
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
