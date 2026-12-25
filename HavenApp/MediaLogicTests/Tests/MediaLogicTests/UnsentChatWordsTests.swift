import XCTest
@testable import MediaLogic

/// Private and group chats: nothing you typed is lost, and nothing goes out
/// after Remove or in a mode the chat can't use.
final class UnsentChatWordsTests: XCTestCase {
    private let ref = try! GroupRef.make(relay: "wss://r.example.com", groupId: "cafe").get()
    private let me = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)

    // MARK: Group chats

    private func item(_ id: String, at: Int = 1, failure: String? = nil) -> GroupUnsentStore.Item {
        .init(id: id, ref: ref, text: "hi \(id)", createdAt: at, tags: [["h", "cafe"]], frame: "[\"EVENT\",{}]", failure: failure)
    }

    func testUnsentGroupMessagesAreKeptPerAccount() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "unsent-\(UUID().uuidString)"))
        GroupUnsentStore.save(GroupUnsentStore([item("2", at: 2, failure: "blocked"), item("1")]), account: me, to: defaults)
        XCTAssertEqual(GroupUnsentStore.load(account: me, from: defaults).items, [item("1"), item("2", at: 2, failure: "blocked")])
        XCTAssertEqual(GroupUnsentStore.load(account: other, from: defaults).items, [])
        // The key names the account, so Delete Account takes it.
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.contains("unsent") }
        XCTAssertEqual(keys.count, 1)
        XCTAssertTrue(keys.allSatisfy { AccountDataSweep.belongs($0, hex: me, npub: "npub1x") })
        // The last one sent or removed leaves nothing behind.
        GroupUnsentStore.save(GroupUnsentStore(), account: me, to: defaults)
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.contains("unsent") }.isEmpty)
    }

    func testUnsentGroupMessagesAreCappedNewestKept() {
        let store = GroupUnsentStore((0..<60).map { item("\($0)", at: $0) })
        XCTAssertEqual(store.items.count, GroupUnsentStore.cap)
        XCTAssertEqual(store.items.last?.createdAt, 59)
    }

    func testEveryChangeToUnsentGroupMessagesIsKept() throws {
        let sending = try source("Services/Groups/GroupService+Sending.swift")
        XCTAssertEqual(sending.components(separatedBy: "keepUnsent()").count - 1, 5, "send, remove, sent, failed, left the group")
        let service = try flat("Services/Groups/GroupService.swift")
        XCTAssertFalse(service.contains("outgoing.removeAll()"))
        XCTAssertTrue(service.contains("account = next outgoing = Self.unsent(account: next)"))
        XCTAssertTrue(service.contains("outgoing[event.id] = nil; keepUnsent()"))
    }

    func testAGroupDraftComesBackWithItsNames() throws {
        let drafts = DMDrafts()
        var picked = ChatMentionTokens()
        let label = picked.label(name: "Ann", pubkey: other)
        drafts.set("hey \(label)", mentions: picked, account: me, counterparty: ref.canonicalId)
        let kept = try XCTUnwrap(drafts.draft(account: me, counterparty: ref.canonicalId))
        XCTAssertEqual(kept.text, "hey @Ann")
        XCTAssertEqual(kept.mentions, picked)
        XCTAssertNil(drafts.draft(account: other, counterparty: ref.canonicalId))
        drafts.set("", mentions: ChatMentionTokens(), account: me, counterparty: ref.canonicalId)
        XCTAssertNil(drafts.draft(account: me, counterparty: ref.canonicalId))
        // The next words don't get the last ones' names.
        drafts.set("new", account: me, counterparty: ref.canonicalId)
        XCTAssertEqual(drafts.draft(account: me, counterparty: ref.canonicalId)?.mentions, ChatMentionTokens())
        drafts.keepOnly(account: other)
        XCTAssertNil(drafts.draft(account: me, counterparty: ref.canonicalId))
        XCTAssertTrue(try source("Views/Groups/GroupChatView.swift")
            .contains(".modifier(KeepsGroupDraft(ref: ref, account: groups.account, draft: $draft, mentions: $mentions))"))
    }

    // MARK: Private chats

    func testAChatWithSeveralPeopleOffersNoSwitch() throws {
        let thread = try flat("Views/DMThreadView.swift")
        XCTAssertEqual(thread.components(separatedBy: "useNIP04.toggle()").count - 1, 1, "one way to switch")
        XCTAssertTrue(thread.contains("if !isRoom { Button(action: { withAnimation(Motion.toggle) { useNIP04.toggle() } }) {"))
        // Nothing else turns it on.
        XCTAssertFalse(thread.contains("useNIP04 = "))
    }

    func testRemoveWaitsForATryAgain() throws {
        XCTAssertTrue(try flat("Views/DM/DMSendStatusLine.swift")
            .contains("Button(\"Remove\", role: .destructive, action: onRemove) .disabled(retrying)"))
        let status = try flat("Services/DM/DMService+SendStatus.swift")
        XCTAssertTrue(status.contains("canResend(message), resending.insert(messageId).inserted else { return } defer { resending.remove(messageId) }"))
        XCTAssertTrue(status.contains("guard !resending.contains(messageId) else { return } dropFailed(messageId, in: conversation)"))
        XCTAssertTrue(status.contains("try await send() dropFailed(messageId, in: conversation)"))
    }

    // MARK: Source

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    /// Code only, one space between tokens.
    private func flat(_ path: String) throws -> String {
        try source(path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }.joined(separator: " ")
    }
}
