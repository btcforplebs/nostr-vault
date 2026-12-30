import Combine
import SwiftUI
import XCTest
@testable import MediaLogic

/// Drawing a message asks nobody; a tap asks the account's own relays; the
/// second button asks the author's. The relay in the link is never dialled.
/// Everything goes through a real `LookupSocketPool` on fake sockets, so a
/// request of any kind shows as a dialled address.
@MainActor
final class MessageLinkLoaderTests: XCTestCase {
    private typealias F = MessageLinkFixtures

    private final class FakeSocket: LookupConnection {
        let frameSubject = PassthroughSubject<String, Never>()
        let stateSubject = PassthroughSubject<LookupSocketState, Never>()
        var frames: AnyPublisher<String, Never> { frameSubject.eraseToAnyPublisher() }
        var states: AnyPublisher<LookupSocketState, Never> { stateSubject.eraseToAnyPublisher() }
        var url = ""
        var sent: [String] = []
        var lastFailureTimedOut = false
        func open(_ url: URL) { self.url = url.absoluteString }
        func send(_ text: String) { sent.append(text) }
        func close() {}
        /// The relay can't be reached.
        func fail() { stateSubject.send(.failed) }
        /// The relay refuses the lookup.
        func refuse() {
            stateSubject.send(.connected)
            for sub in sent.compactMap({ LookupSocketPool.route($0) }).filter({ $0.type == "REQ" }).map(\.subId) {
                frameSubject.send("[\"CLOSED\",\"\(sub)\",\"blocked: no\"]")
            }
        }
        /// Connects, answers every open REQ with `events`, then EOSE.
        func answer(_ events: [[String: Any]] = []) {
            stateSubject.send(.connected)
            let subs = sent.compactMap { LookupSocketPool.route($0) }.filter { $0.type == "REQ" }.map(\.subId)
            for sub in subs {
                for event in events {
                    let data = try! JSONSerialization.data(withJSONObject: ["EVENT", sub, event] as [Any])
                    frameSubject.send(String(data: data, encoding: .utf8)!)
                }
                frameSubject.send("[\"EOSE\",\"\(sub)\"]")
            }
        }
    }

    private var own = ["wss://mine-one.example", "wss://mine-two.example"]
    private let author = "wss://authors-own.example"
    private let index = "wss://index.example"
    private let vault = "ws://127.0.0.1:3355"

    private var sockets: [FakeSocket] = []
    private var onDevice: [String: MessageLinkPost] = [:]
    private var deletedHere = Set<String>()
    private var vaultURLs: [String] = []
    private var known: [String: [String]] = [:]
    private var account = "me"
    private var valid = true
    private var remote: [String] = []

    private var dialled: [String] { sockets.map(\.url) }
    private func socket(_ url: String) throws -> FakeSocket { try XCTUnwrap(sockets.last { $0.url == url }, url) }

    private func loader() -> MessageLinkLoader {
        let pool = LookupSocketPool(makeConnection: { [unowned self] in let s = FakeSocket(); self.sockets.append(s); return s },
                                    schedule: { _, _ in }, currentAccount: { "" })
        return MessageLinkLoader(pool: pool, reach: .init(
            account: { [unowned self] in self.account },
            onDevice: { [unowned self] in self.onDevice[$0] },
            isDeleted: { [unowned self] in self.deletedHere.contains($0) },
            deviceVault: { [unowned self] in self.vaultURLs.compactMap { URL(string: $0) } },
            remoteVault: { [unowned self] in self.remote.compactMap { URL(string: $0) } },
            ownRelays: { [unowned self] in self.own.compactMap { URL(string: $0) } },
            authorRelays: { [unowned self] in self.known[$0] },
            relayListIndexes: { [unowned self] in [URL(string: self.index)!] },
            isValid: { [unowned self] _ in self.valid }))
    }

    private func event(id: String = F.postID, by pubkey: String = F.alice, kind: Int = 1, at: Int = 1_700_000_000,
                       tags: [[String]] = [], content: String = "hello") -> [String: Any] {
        ["id": id, "pubkey": pubkey, "kind": kind, "created_at": at, "tags": tags, "content": content, "sig": "00"]
    }

    private func ref(_ code: String) -> MessageLinks.Ref { MessageLinks.split("nostr:" + code).cards[0] }

    // MARK: - Drawing

    /// Every link type there is, in one message each and together. The one
    /// lookup this leaves out is older and not on this path: a group chat
    /// fetches the names of people its words mention with `nostr:npub…`
    /// (GroupChatProfiles, called by GroupChatView).
    func testDrawingEveryLinkTypeAsksNobody() {
        let kinds = [30023, 30024, 30311, 36787, 31337, 30054, 30000, 30003, 30015, 30030, 34139, 39089, 39092,
                     30018, 30020, 30402, 30403, 39000, 34235, 31234]
        var codes = kinds.map { F.naddr($0) } + [F.note(), F.nevent(), F.nevent(author: nil), F.nevent(kind: 20),
                                                 F.nevent(kind: 1111), F.nevent(kind: 7), F.npub(F.alice), F.nprofile(F.bob)]
        codes += codes.map { "nostr:" + $0 }
        codes += ["https://nostrvault.app/thread/" + F.nevent(), "https://nostrvault.app/p/" + F.npub(F.alice),
                  "https://nostrvault.app/g/" + F.naddr(39000), "https://example.com/page", "https://x.example/a.jpg",
                  MessageInvoiceTests.coffee, MessageCashuTests.token, "https://a.example/a.mp3"]
        let loader = loader()
        var drawn = 0
        for text in codes + [codes.joined(separator: " ")] {
            _ = MessagePreview.text(text)
            _ = MessageLinks.attributed(text, names: [:])
            for card in MessageLinks.split(text).cards {
                let entry = loader.entry(for: card)
                loader.drawn(entry)
                let host = NSHostingController(rootView: face(entry.state, label: entry.label))
                _ = host.sizeThatFits(in: CGSize(width: 260, height: 1000))
                XCTAssertEqual(entry.state, .idle)
                drawn += 1
            }
        }
        XCTAssertGreaterThan(drawn, 30)
        XCTAssertEqual(dialled, [], "drawing a message asked for something")
        // The control: the same loader does dial once it is tapped.
        loader.load(loader.entry(for: ref(F.note())))
        XCTAssertEqual(dialled, own)
    }

    func testTheVaultOnThisDeviceIsReadOnceAndFillsTheCard() throws {
        vaultURLs = [vault]
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.drawn(entry); loader.drawn(entry)
        XCTAssertEqual(dialled, [vault])
        XCTAssertEqual(entry.state, .idle, "still Tap to load while it looks")
        try socket(vault).answer([event()])
        guard case .filled(let post) = entry.state else { return XCTFail("\(entry.state)") }
        XCTAssertEqual(post.content, "hello")
        XCTAssertEqual(dialled, [vault])
    }

    /// Asked for a relay list by kind, the vault's engine fetches it from
    /// other relays, so a link to one leaves the vault alone.
    func testALinkToARelayListDoesNotReadTheVault() {
        vaultURLs = [vault]
        let loader = loader()
        for kind in [0, 3, 10002, 10050, 20000, 40000] {
            loader.drawn(loader.entry(for: ref(F.naddr(kind))))
        }
        XCTAssertEqual(dialled, [])
        // Nor does the tap, wherever the vault runs.
        remote = ["wss://my-vault.example/feed"]
        for kind in [10002, 10050] { loader.load(loader.entry(for: ref(F.naddr(kind)))) }
        XCTAssertEqual(dialled, own)
    }

    func testAVaultOnAnotherMachineWaitsForTheTap() {
        remote = ["wss://my-vault.example/feed"]
        let loader = loader()
        let entry = loader.entry(for: ref(F.naddr(30023)))
        loader.drawn(entry)
        XCTAssertEqual(dialled, [])
        loader.load(entry)
        XCTAssertEqual(dialled, remote + own)
    }

    func testAMissInTheVaultWaitsForTheTap() throws {
        vaultURLs = [vault]
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        loader.drawn(entry)
        try socket(vault).answer()
        loader.drawn(entry)
        XCTAssertEqual(entry.state, .idle)
        XCTAssertEqual(dialled, [vault])
    }

    func testAPostOnThisDeviceIsFilledAtOnce() {
        onDevice[F.postID] = MessageLinkPost(event: event())
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        loader.drawn(entry)
        XCTAssertEqual(entry.state, .filled(onDevice[F.postID]!))
        XCTAssertEqual(dialled, [])
    }

    // MARK: - Tapping

    func testATapAsksTheAccountsOwnRelaysOnly() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.load(entry); loader.load(entry)
        XCTAssertEqual(entry.state, .loading)
        XCTAssertEqual(dialled, own)
        try socket(own[0]).answer()
        XCTAssertEqual(entry.state, .loading, "one relay is still looking")
        try socket(own[1]).answer([event()])
        guard case .filled = entry.state else { return XCTFail("\(entry.state)") }
        loader.load(entry); loader.lookOnAuthorRelays(entry)
        XCTAssertEqual(dialled, own)
        for sent in sockets.flatMap(\.sent) { XCTAssertFalse(sent.contains(F.hint)) }
    }

    func testNotFoundThenTheAuthorsRelays() throws {
        known[F.alice] = [author, "ws://192.168.1.4:80", own[0]]
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.lookOnAuthorRelays(entry)
        XCTAssertEqual(dialled, [], "not before the first look")
        loader.load(entry)
        for url in own { try socket(url).answer() }
        XCTAssertEqual(entry.state, .notFound)
        XCTAssertTrue(entry.canAskAuthor)
        XCTAssertEqual(dialled, own, "a miss goes nowhere by itself")
        loader.lookOnAuthorRelays(entry)
        XCTAssertEqual(dialled, own + [author], "public ones not yet asked")
        try socket(author).answer()
        XCTAssertEqual(entry.state, .notOnAuthorRelays)
        XCTAssertFalse(entry.canAskAuthor)
    }

    func testAnUnknownAuthorsRelayListIsLookedUpFirst() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.load(entry)
        for url in own { try socket(url).answer() }
        loader.lookOnAuthorRelays(entry)
        XCTAssertEqual(dialled, own + [index])
        for url in own { try socket(url).answer() }
        try socket(index).answer([
            event(id: F.bob, by: F.bob, kind: 10002, tags: [["r", "wss://not-the-author.example"]]),
            event(id: F.alice, kind: 10002, tags: [["r", author], ["r", "wss://reads.example", "read"]]),
        ])
        XCTAssertEqual(dialled, own + [index, author])
        try socket(author).answer([event()])
        guard case .filled = entry.state else { return XCTFail("\(entry.state)") }
    }

    /// "Not on your relays" is only said once one of them looked.
    func testWithNoRelayToAskTheCardGoesBackToTapToLoad() throws {
        own = []; vaultURLs = [vault]
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.load(entry)
        XCTAssertEqual(entry.state, .loading)
        try socket(vault).answer()
        XCTAssertEqual(entry.state, .idle, "only the vault on this device looked")
        let list = loader.entry(for: ref(F.naddr(10002)))
        loader.load(list)
        XCTAssertEqual(list.state, .idle, "nobody was asked")
        XCTAssertEqual(dialled, [vault])
    }

    func testWhenNoRelayAnswersTheCardGoesBackToTapToLoad() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.nevent()))
        loader.load(entry)
        try socket(own[0]).fail()
        try socket(own[1]).refuse()
        XCTAssertEqual(entry.state, .idle)
        XCTAssertFalse(entry.canAskAuthor)
        // One answer is enough to say it isn't there.
        loader.load(entry)
        try socket(own[1]).answer()
        XCTAssertEqual(entry.state, .notFound)
    }

    /// The same for the author's: said only once one of theirs looked.
    func testWhenNoneOfTheAuthorsRelaysAnswersTheButtonStays() throws {
        var kept: [MessageLinkLoader] = []
        func missed(_ write: [String]) throws -> MessageLinkLoader.Entry {
            sockets = []; known[F.alice] = write
            let loader = loader()
            kept.append(loader)
            let entry = loader.entry(for: ref(F.nevent()))
            loader.load(entry)
            for url in own { try socket(url).answer() }
            loader.lookOnAuthorRelays(entry)
            return entry
        }
        for none in [[], ["ws://192.168.1.4:80"]] {
            XCTAssertEqual(try missed(none).state, .notFound, "nobody to ask")
        }
        let entry = try missed([author])
        try socket(author).fail()
        XCTAssertEqual(entry.state, .notFound)
        XCTAssertTrue(entry.canAskAuthor)
        XCTAssertEqual(try missed([own[0]]).state, .notOnAuthorRelays, "theirs is one of yours, and it looked")
    }

    func testAVaultOnAnotherMachineCountsAsAskedOnATap() throws {
        own = []; remote = ["wss://my-vault.example/feed"]
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        loader.load(entry)
        try socket(remote[0]).answer()
        XCTAssertEqual(entry.state, .notFound)
    }

    func testNoSecondButtonWithoutAnAuthor() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        loader.load(entry)
        for url in own { try socket(url).answer() }
        XCTAssertEqual(entry.state, .notFound)
        XCTAssertFalse(entry.canAskAuthor)
        loader.lookOnAuthorRelays(entry)
        XCTAssertEqual(dialled, own)
    }

    // MARK: - What counts as an answer

    func testAForgedWrongOrFutureAnswerIsNotShown() throws {
        for (ok, wrong) in [(false, event()), (true, event(id: F.bob)), (true, event(at: 9_999_999_999))] {
            sockets = []; valid = ok
            let loader = loader()
            let entry = loader.entry(for: ref(F.note()))
            loader.load(entry)
            for url in own { try socket(url).answer([wrong]) }
            XCTAssertEqual(entry.state, .notFound)
        }
    }

    func testTheNewestVersionOfAnAddressWins() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.naddr(30023)))
        loader.load(entry)
        try socket(own[0]).answer([event(id: F.postID, kind: 30023, at: 1_700_000_100, tags: [["d", "slug"], ["title", "New"]])])
        try socket(own[1]).answer([event(id: F.bob, kind: 30023, at: 1_700_000_000, tags: [["d", "slug"], ["title", "Old"]])])
        guard case .filled(let post) = entry.state else { return XCTFail("\(entry.state)") }
        XCTAssertEqual(post.title(), "New")
    }

    func testADeletedPostSaysSoAndIsNeverAskedForAgain() throws {
        let first = loader()
        let entry = first.entry(for: ref(F.nevent()))
        first.load(entry)
        try socket(own[0]).answer([event(), event(id: F.bob, kind: 5, tags: [["e", F.postID]])])
        XCTAssertEqual(entry.state, .deleted)
        try socket(own[1]).answer([event()])
        XCTAssertEqual(entry.state, .deleted, "a relay that still has it changes nothing")
        // Nor for another account, whose card is new.
        account = "other"; sockets = []; vaultURLs = [vault]
        let again = first.entry(for: ref(F.nevent()))
        first.drawn(again); first.load(again); first.lookOnAuthorRelays(again)
        XCTAssertEqual(again.state, .deleted)
        XCTAssertEqual(dialled, [])
    }

    /// What a private message links to leaves no record on disk.
    func testNothingIsWrittenToDisk() throws {
        for path in ["MessageLinkLoader.swift", "MessageLinkPost.swift", "MessageLinks.swift"] {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/MediaLogic/\(path)")
            let text = try String(contentsOf: file, encoding: .utf8)
            for store in ["UserDefaults", "FileManager", ".write("] { XCTAssertFalse(text.contains(store), "\(path): \(store)") }
        }
    }

    func testOnlyTheAuthorCanDelete() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        loader.load(entry)
        try socket(own[0]).answer([event(id: F.bob, by: F.bob, kind: 5, tags: [["e", F.postID]])])
        XCTAssertEqual(entry.state, .loading)
        try socket(own[1]).answer([event()])
        guard case .filled = entry.state else { return XCTFail("\(entry.state)") }
        // A link naming the wrong author marks only itself.
        let wrong = loader.entry(for: ref(F.nevent(author: F.bob)))
        XCTAssertFalse(wrong === entry)
    }

    /// The author in the link is the sender's word: their deletion says nothing until the post is found.
    func testADeletionCountsOnlyOnceThePostIsFound() throws {
        let loader = self.loader()
        let entry = loader.entry(for: ref(F.nevent(author: F.bob)))
        loader.load(entry)
        try socket(own[0]).answer([event(id: F.alice, by: F.bob, kind: 5, tags: [["e", F.postID]])])
        try socket(own[1]).answer()
        XCTAssertEqual(entry.state, .notFound)
        // A deletion seen before the post counts once the post shows who wrote it.
        sockets = []
        let second = self.loader()
        let real = second.entry(for: ref(F.nevent()))
        second.load(real)
        try socket(own[0]).answer([event(id: F.bob, kind: 5, tags: [["e", F.postID]])])
        XCTAssertEqual(real.state, .loading)
        try socket(own[1]).answer([event()])
        XCTAssertEqual(real.state, .deleted)
        // An address names its author, so its deletion counts alone.
        sockets = []
        let third = self.loader()
        let address = third.entry(for: ref(F.naddr(30023)))
        third.load(address)
        try socket(own[0]).answer([event(id: F.bob, kind: 5, tags: [["a", "30023:\(F.alice):slug"]])])
        XCTAssertEqual(address.state, .deleted)
    }

    func testAnAddressPublishedAgainAfterItsDeletionShows() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.naddr(30023)))
        loader.load(entry)
        try socket(own[0]).answer([event(kind: 30023, at: 1_700_000_200, tags: [["d", "slug"], ["title", "Back"]]),
                                   event(id: F.bob, kind: 5, at: 1_700_000_100, tags: [["a", "30023:\(F.alice):slug"]])])
        guard case .filled = entry.state else { return XCTFail("\(entry.state)") }
    }

    func testYourOwnDeletedPost() {
        deletedHere = [F.postID]
        onDevice[F.postID] = MessageLinkPost(event: event())
        XCTAssertEqual(loader().entry(for: ref(F.note())).state, .deleted)
    }

    func testAnotherAccountStartsFresh() {
        let loader = loader()
        let mine = loader.entry(for: ref(F.note()))
        account = "other"
        XCTAssertFalse(loader.entry(for: ref(F.note())) === mine)
    }

    // MARK: - Blocked and muted

    private func hidden(_ entry: MessageLinkLoader.Entry, blocked: Set<String> = [], mutes: MuteList = .empty) -> String? {
        MessageLinkHide.words(ref: entry.ref, post: entry.post, blocked: blocked, mutes: mutes) {
            mutes.hides(id: $0.id, content: $0.content, tags: $0.tags)
        }
    }

    func testABlockedPersonsPostIsHidden() {
        let loader = loader()
        let link = loader.entry(for: ref(F.naddr(30023)))
        XCTAssertNil(hidden(link))
        XCTAssertEqual(hidden(link, blocked: [F.alice]), "Quote from someone you blocked", "the link names them, before any tap")
        onDevice[F.postID] = MessageLinkPost(event: event())
        let here = loader.entry(for: ref(F.note()))
        XCTAssertEqual(hidden(here, blocked: [F.alice]), "Quote from someone you blocked")
        XCTAssertNil(hidden(here), "unblocked: it shows again")
        // The post decides, not who the link says wrote it.
        XCTAssertNil(hidden(loader.entry(for: ref(F.nevent(author: F.bob))), blocked: [F.bob]))
    }

    func testAPostYourMuteListHides() {
        onDevice[F.postID] = MessageLinkPost(event: event(tags: [["t", "Spam"]], content: "buy a gadget"))
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        for tag in [["word", "gadget"], ["t", "spam"], ["e", F.postID]] {
            XCTAssertEqual(hidden(entry, mutes: MuteList(publicTags: [tag])), "Quote hidden by your mute list", "\(tag)")
        }
        XCTAssertNil(hidden(entry, mutes: MuteList(publicTags: [["word", "other"]])))
        let notHere = loader.entry(for: ref(F.note(F.bob)))
        XCTAssertEqual(hidden(notHere, mutes: MuteList(publicTags: [["e", F.bob]])), "Quote hidden by your mute list")
    }

    func testAPostThatTurnsOutToBeFromSomeoneBlocked() throws {
        let loader = loader()
        let entry = loader.entry(for: ref(F.note()))
        XCTAssertNil(hidden(entry, blocked: [F.alice]), "the link doesn't say who wrote it")
        loader.load(entry)
        try socket(own[0]).answer([event()])
        XCTAssertEqual(hidden(entry, blocked: [F.alice]), "Quote from someone you blocked")
        // A stream is its host's, whoever signed it.
        let stream = loader.entry(for: ref(F.naddr(30311)))
        XCTAssertNil(hidden(stream, blocked: [F.bob]))
        loader.load(stream)
        try socket(own[0]).answer([event(id: F.bob, kind: 30311, tags: [["d", "slug"], ["p", F.bob, "", "Host"]])])
        XCTAssertEqual(hidden(stream, blocked: [F.bob]), "Quote from someone you blocked")
    }

    /// A hidden card draws the same whatever the post holds, at the same height.
    func testAHiddenCardShowsNothingOfThePost() throws {
        let post = MessageLinkPost(event: event(tags: [["title", "Secret title"], ["summary", "Secret words"]]))!
        func drawn(_ view: some View) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: view.frame(width: 240).background(Color.white)).nsImage?.tiffRepresentation)
        }
        let full = try drawn(face(.filled(post), hidden: MessageLinkHide.blocked, ask: true))
        XCTAssertEqual(full, try drawn(face(.idle, hidden: MessageLinkHide.blocked, author: nil)))
        XCTAssertNotEqual(full, try drawn(face(.filled(post))), "the control: shown, it does differ")
    }

    // MARK: - Height

    private func face(_ state: MessageLinkLoader.State, label: String = "Article", scale: CGFloat = 1, hidden: String? = nil,
                      ask: Bool = false, author: String? = "Alice") -> some View {
        MessageLinkCardFace(label: label, author: author, state: state, hidden: hidden, cover: state == .idle ? nil : Image(systemName: "photo"),
                            onAskAuthor: ask ? {} : nil, tint: .purple, font: { .system(size: $0 * scale, weight: $1) })
    }

    func testTheCardIsOneHeightInEveryState() {
        let long = String(repeating: "A long title that wraps ", count: 20)
        let full = MessageLinkPost(event: event(tags: [["title", long], ["summary", long]]))!
        let short = MessageLinkPost(event: event(content: "ok"))!
        for scale in [0.85, 1, 1.4] as [CGFloat] {
            func height<V: View>(_ view: V) -> CGFloat {
                NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 240, height: 5000)).height
            }
            let first = height(face(.idle, scale: scale))
            XCTAssertGreaterThan(first, 40)
            for state in [.loading, .notFound, .notOnAuthorRelays, .deleted, .filled(full), .filled(short)] as [MessageLinkLoader.State] {
                XCTAssertEqual(height(face(state, scale: scale)), first, "\(state) x\(scale)")
                XCTAssertEqual(height(face(state, scale: scale, ask: true, author: nil)), first, "\(state) x\(scale), button")
                XCTAssertEqual(height(face(state, scale: scale, hidden: MessageLinkHide.muted)), first, "\(state) x\(scale), hidden")
            }
        }
    }

    func testTheWordsForEachState() {
        let words = { MessageLinkCardFace.words($0).title }
        XCTAssertEqual(words(.idle), "Tap to load")
        XCTAssertEqual(words(.notFound), "Not on your relays")
        XCTAssertEqual(words(.notOnAuthorRelays), "Not on the author's relays")
        XCTAssertEqual(words(.deleted), "This post was deleted")
    }
}
