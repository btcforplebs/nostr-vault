import XCTest

/// A user's lists are never overwritten by accident (Logen 2026-10-31): kind 0, 3, 10000, 10002, 10006, 10015,
/// 10050 and 10063 are signed only from the places listed here. Any new place that signs one of them, or any new
/// signing call that takes its kind from a variable, fails this test until someone reviews it and adds it.
/// Paths from Tron's audit at 633d5552 (RESEARCH/NV_LIST_OVERWRITE_AUDIT_633D5552.md). Android twin:
/// UserListSignGuardTest.kt.
///
/// The last tests pin the fixes for the live paths the audit found (iPhone/Mac, 2026-10-31): nothing signs a list
/// on load, a Save edits the newest copy fetched right before it, and one relay saying "none" is not "you have none".
final class UserListSignGuardTests: XCTestCase {

    private static let listKinds: Set<String> = ["0", "3", "10000", "10002", "10003", "10006", "10015", "10050", "10063"]

    /// A sign call and its kind argument (not a declaration).
    private static let signCall = try! NSRegularExpression(
        pattern: #"(?<!func )\b(signEventAsync|signEvent|publishEntryList)\s*\(\s*(?:kind:\s*)?([A-Za-z0-9_.]+)"#)

    /// The app's own sources (not the tests), keyed by path under HavenApp/, whitespace collapsed.
    private static let sources: [String: String] = {
        let appRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()   // HavenApp
        var out: [String: String] = [:]
        for dir in ["HavenApp", "HavenApp-iOS", "NostrVaultShare", "NostrVaultWidgets"] {
            let base = appRoot.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let rel = dir + url.path.dropFirst(base.path.count)
                out[rel] = collapse(text)
            }
        }
        return out
    }()

    private static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func calls(in text: String) -> [String] {
        let ns = text as NSString
        return signCall.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 2)) }
    }

    /// (files that sign a list kind -> kinds, files that sign a kind they are handed -> argument).
    private func scan() -> ([String: Set<String>], [String: Set<String>]) {
        var lists: [String: Set<String>] = [:], generic: [String: Set<String>] = [:]
        for (path, text) in Self.sources {
            for arg in Self.calls(in: text) {
                if Self.listKinds.contains(arg) { lists[path, default: []].insert(arg) }
                else if Int(arg) == nil { generic[path, default: []].insert(arg) }
            }
        }
        return (lists, generic)
    }

    func testThePatternCatchesEveryWayAListIsSigned() {
        XCTAssertGreaterThan(Self.sources.count, 300, "the app's sources were found")
        let samples = [
            "guard let event = await NostrService.shared.signEventAsync(\n kind: 3, content: c, tags: t)",
            "await signEventAsync(kind: 10063, content: \"\", tags: tags)",
            "await publishEntryList(kind: 10006, name: \"relay\"",
        ]
        XCTAssertEqual(samples.flatMap { Self.calls(in: Self.collapse($0)) }, ["3", "10063", "10006"])
        XCTAssertEqual(Self.calls(in: "func signEventAsync(kind: Int, content: String"), [], "a declaration is not a call")
    }

    func testOnlyThesePlacesSignAUserList() {
        XCTAssertEqual(scan().0, [
            // Follow / unfollow taps, and (⛔ below) the self-heal on load, through publishContactList.
            "HavenApp/Services/Feed/FeedService+Follow.swift": ["3"],
            // Interests: the hashtag follow tap.
            "HavenApp/Services/InterestListService.swift": ["10015"],
            // 10000 Block, 10006 relay sets, 10063 media servers.
            "HavenApp/Services/Nostr/NostrService+ListPublishing.swift": ["10000", "10006", "10063"],
            // 10000 Settings › Blocked › Muted words: only on a tap, on the newest list (muteListEditBase).
            "HavenApp/Services/Nostr/NostrService+MutedWords.swift": ["10000"],
            // Save in Relays.
            "HavenApp/Services/Nostr/NostrService+RelayListSave.swift": ["10002", "10050"],
            // A desktop Vault switch (Desktop Vaults P3): only on a tap, one Vault's
            // entry changed on the newest list, nothing signed unless the lookup settled.
            "HavenApp/Services/Nostr/DesktopVaultListEdit.swift": ["10002", "10050", "10063"],
            // Delete Account: the blank profile, owner-signed, before the erase request (LeaveNostr).
            "HavenApp/Services/LeaveNostrService.swift": ["0"],
            // Save in Edit profile.
            "HavenApp/Views/Profile/ProfileEditView.swift": ["0"],
            // A new account finishing setup (no list exists yet).
            "HavenApp/Views/SetupWizard/SetupWizardView.swift": ["0", "10002"],
        ])
    }

    func testNoNewSignerTakesItsKindFromAVariable() {
        // Each of these signs a kind it is handed. A new one could sign a list; review it, then add it here.
        XCTAssertEqual(scan().1, [
            // The wallet's own events on this device's vault: 17375, 7375, 7374, 7376 and their deletions (CashuVaultSync).
            "HavenApp/Services/Cashu/CashuVaultLink.swift": ["kind"],
            // Group messages, reactions, joins, leaves and admin actions (GroupKinds), only to the group's relay.
            "HavenApp/Services/Groups/GroupService+Sending.swift": ["kind"],
            // 27235, the sign-in for one request to a group's relay.
            "HavenApp/Services/Groups/GroupService+RelayInvite.swift": ["RelayMembership.httpAuthKind"],
            "HavenApp/Services/ModePostPublisher.swift": ["kind"],
            "HavenApp/Services/NIP17Service.swift": ["eventJSON"],
            // The manifest of a site hosted on this Mac: 15128 or 35128 (NsiteHostLogic.kind).
            "HavenApp/Services/NsiteHost/NsiteManifestPublisher.swift": ["eventJSON"],
            "HavenApp/Services/Nostr/NostrService+ListMerge.swift": ["kind"], // List backups › Merge: only on the Save tap, after a fresh editBase matching the merged base and the undo copy in the vault; kinds limited to ListVersionMerge.kinds
            "HavenApp/Services/Nostr/NostrService+ListPublishing.swift": ["kind"],
            // Restore of a list version the vault kept: only on a tap, after a fresh
            // editBase, the undo copy in the vault, and the person seeing the change.
            "HavenApp/Services/Nostr/NostrService+ListRestore.swift": ["old.kind"],
            // Emoji list (10030) and emoji sets (30030) through ListVersionSave: a fresh editBase, the undo copy
            // in the vault first, the vault keeps the new version before relays (EmojiListHistoryGuardTests).
            "HavenApp/Services/Nostr/NostrService+ListVersionSave.swift": ["kind"],
            "HavenApp/Services/Nostr/NostrService+Lookups.swift": ["VertexReputation.requestKind"],
            // Podcasts: 10154, 10064 and 10164 only, on a publish or remove tap, after a fresh editBase, as the account that tapped.
            "HavenApp/Services/Podcast/PodcastPublisher.swift": ["t.kind"],
            "HavenApp/Services/Nostr/NostrService+Signing.swift": ["_", "eventJSON", "kind"],
        ])
    }

    // MARK: - The audit's live paths (Tron 633d5552), fixed 2026-10-31.

    private func src(_ path: String) -> String { Self.sources[path] ?? "" }

    func testLoadingTheFollowListNeverReSignsIt() throws {
        XCTAssertFalse(src("HavenApp/Services/Feed/FeedService+ContactList.swift").contains("self.publishContactList()"))
    }

    func testAFollowTapReadsTheNewestKind3BeforeSigning() throws {
        let follow = src("HavenApp/Services/Feed/FeedService+Follow.swift")
        XCTAssertNotNil(follow.range(of: #"lookupNewestReplaceable\( ?kind: 3,"#, options: .regularExpression))
        XCTAssertTrue(follow.contains("ListMerge.contactEdit(base: base.tags, before: before, after: attempted)"),
                      "the tap's change goes onto the fetched list, every other tag kept")
    }

    func testOneRelaySayingNoneIsNotEnoughToPublishA10063Or10006() throws {
        let publishing = src("HavenApp/Services/Nostr/NostrService+ListPublishing.swift")
        XCTAssertFalse(publishing.contains("lookup.event == nil && lookup.answered == 0"))
        XCTAssertFalse(publishing.contains("} else { existing = serverLists[owner] ?? [] }"))
    }

    func testOneRelayAnsweringIsNotEnoughToPublishA10015() throws {
        XCTAssertFalse(src("HavenApp/Services/InterestListService.swift").contains("newest != nil || answered > 0"))
    }

    func testSaveInRelaysReadsTheNewestListAtSave() throws {
        let view = src("HavenApp/Views/RelayMatrixView.swift")
        let saver = src("HavenApp/Services/RelayListSaver.swift")
        let save = saver.components(separatedBy: "func save(").last?
            .components(separatedBy: "private func commit(").first ?? ""
        XCTAssertTrue(save.contains("await NostrService.shared.lookupRelayLists(for: account)"), "Save reads the lists again")
        // Each list checked on its own, so a refusal names the list (Tron #3508 1); RelaySaveTrail.checks runs
        // RelaysPageLogic.checks, which runs saveCheck per list. Every lookup is followed by a check.
        XCTAssertEqual(save.components(separatedBy: "lookupRelayLists(for: account)").count,
                       save.components(separatedBy: "trail.checks(opened: state.published, fresh: fresh, plan: plan)").count)
        XCTAssertTrue(save.contains("RelaysPageLogic.refusal(relayList: checks.relayList, dmInbox: checks.dmInbox)"))
        XCTAssertTrue(src("HavenApp/Models/RelaySaveTrail.swift").contains("RelaysPageLogic.checks(opened:"))
        // An account switch starts a new trail, and a Save or answer from before it never counts (Tron, #4021).
        XCTAssertTrue(view.contains("$activeAccountHexPubkey"))
        XCTAssertTrue(saver.contains("if account != self.account { switched(to: account) }"))
        XCTAssertTrue(saver.contains("trail.switchedAccount()"))
        XCTAssertTrue(save.contains("guard draft == state, trail.isStill(visit, account: self.account) else"))
        // A lookup answers for the account and page it started on, or not at all, before it touches the draft.
        let lookUp = saver.components(separatedBy: "func lookUp(").last?.components(separatedBy: "func plan(for").first ?? ""
        let steps = ["let visit = trail.visit(account)", "lookupRelayLists(for: account)",
                     "guard trail.isStill(visit, account: self.account) else { return }",
                     "guard trail.reloads(from: published) else", "draft = state"].map { lookUp.range(of: $0)?.lowerBound }
        XCTAssertFalse(steps.contains(nil), lookUp)
        XCTAssertEqual(steps.compactMap { $0 }, steps.compactMap { $0 }.sorted())
        XCTAssertEqual(saver.components(separatedBy: "trail.settled(").count, saver.components(separatedBy: "signedAt: signedAt, of: page)").count)
    }
}
