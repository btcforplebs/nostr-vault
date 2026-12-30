import SwiftUI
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
            .contains(".modifier(KeepsGroupDraft(ref: ref, account: groups.account, openedAs: $openedAs, draft: $draft, mentions: $mentions) {"))
    }

    /// Both accounts are in the group, so the chat is still open after a switch.
    @MainActor
    func testAnotherAccountNeverGetsYourHalfTypedWords() async throws {
        let model = OpenGroupChat(account: me)
        let window = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OpenGroupChatView(model: model, ref: ref))
        window.orderBack(nil)
        defer { window.close(); DMDrafts.shared.keepOnly(account: "none") }
        try await settle { model.openedAs == self.me }
        XCTAssertEqual(model.openedAs, me)
        model.draft = "for my group"
        try await settle { DMDrafts.shared.text(account: self.me, counterparty: self.ref.canonicalId) != nil }
        XCTAssertEqual(DMDrafts.shared.text(account: me, counterparty: ref.canonicalId), "for my group")

        model.account = other
        try await settle { model.closed == 1 }
        XCTAssertEqual(model.draft, "", "the box is empty")
        XCTAssertEqual(model.closed, 1)
        XCTAssertEqual(model.kept, ["\(me): for my group"], "handed over before the box is emptied")
        // A key pressed while it closes.
        model.draft = "for my group!"
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(DMDrafts.shared.text(account: other, counterparty: ref.canonicalId))
        XCTAssertFalse(DMChatAccountGuard.maySend(openedAs: model.openedAs, active: model.account))
    }

    @MainActor
    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testAGroupMessageOnlyGoesOutAsTheAccountThatWroteIt() throws {
        let chat = try flat("Views/Groups/GroupChatView.swift")
        XCTAssertTrue(chat.contains("guard DMChatAccountGuard.maySend(openedAs: openedAs, active: account) else {"))
        XCTAssertTrue(chat.contains("groups.send(text, to: ref, extraTags: replyTags, lock: lock)"))
        XCTAssertTrue(chat.contains("GroupMediaSender(ref: ref, lock: lock)"))
        XCTAssertTrue(chat.contains("if groups.mayGo(lock) { giveBack(why) } else { keepForSender(words, account: lock.account) }"),
                      "the words don't come back into another account's box")
        XCTAssertTrue(chat.contains("guard !sending, !offScreen, DMChatAccountGuard.maySend(openedAs: openedAs, active: groups.account),"),
                      "a chat closing after a switch doesn't take what the next account left")
        XCTAssertTrue(try flat("Views/Groups/GroupMediaSender.swift").contains("extraTags: imetas + extraTags, lock: lock)"))
        XCTAssertTrue(try flat("Services/Groups/GroupService+Sending.swift")
            .contains("guard mayGo(lock) else { return ChatAccountChanged.message }"))
    }

    func testAFactoryResetForgetsEveryAccountsUnsentGroupMessages() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "unsent-\(UUID().uuidString)"))
        for account in [me, other] { GroupUnsentStore.save(GroupUnsentStore([item("1")]), account: account, to: defaults) }
        defaults.set(1, forKey: "groups.other")
        GroupUnsentStore.forgetAll(in: defaults)
        for account in [me, other] { XCTAssertEqual(GroupUnsentStore.load(account: account, from: defaults).items, []) }
        XCTAssertEqual(defaults.integer(forKey: "groups.other"), 1)
        XCTAssertTrue(try flat("Services/ResetLeftovers.swift").contains("static func clear() { CredentialStore.deleteAll() GroupUnsentStore.forgetAll()"))
    }

    /// A notification can open one chat over another: nothing carries over.
    func testAChatOpenedOverAnotherStartsAfresh() throws {
        let inbox = try flat("Views/DMInboxView.swift")
        XCTAssertTrue(inbox.contains("GroupChatView(ref: ref) { openedGroup = $0 } .environmentObject(nostrService) .id(ref)"))
        XCTAssertTrue(inbox.contains("DMThreadView(counterpartyPubkey: pubkey) .environmentObject(nostrService) .environmentObject(configService) .id(pubkey)"))
    }

    // MARK: Private chats

    func testAChatWithSeveralPeopleOffersNoSwitch() throws {
        let thread = try flat("Views/DMThreadView.swift")
        XCTAssertEqual(thread.components(separatedBy: "useNIP04.toggle()").count - 1, 1, "one way to switch")
        XCTAssertTrue(thread.contains("if !isRoom { Button(action: { withAnimation(Motion.toggle) { useNIP04.toggle() } }) {"))
        // Nothing else turns it on.
        XCTAssertFalse(thread.contains("useNIP04 = "))
        // A group chat ignores it, for words and for photos.
        XCTAssertTrue(thread.contains("private var legacy: Bool { useNIP04 && !isRoom }"))
        XCTAssertTrue(thread.contains("if legacy { await sendLegacy("))
        XCTAssertEqual(thread.components(separatedBy: "useNIP04").count - 1, 4, "declared, read once, toggled, and passed to sendDM")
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

/// An open group chat's box, with the real modifier on it.
@MainActor
private final class OpenGroupChat: ObservableObject {
    @Published var account: String
    @Published var openedAs: String?
    @Published var draft = ""
    @Published var mentions = ChatMentionTokens()
    var closed = 0, kept: [String] = []
    init(account: String) { self.account = account }
}

private struct OpenGroupChatView: View {
    @ObservedObject var model: OpenGroupChat
    let ref: GroupRef
    var body: some View {
        Text(model.draft).modifier(KeepsGroupDraft(ref: ref, account: model.account, openedAs: $model.openedAs, draft: $model.draft,
                                                   mentions: $model.mentions) {
            model.closed += 1
            model.kept.append("\($0): \(model.draft)")
        })
    }
}
