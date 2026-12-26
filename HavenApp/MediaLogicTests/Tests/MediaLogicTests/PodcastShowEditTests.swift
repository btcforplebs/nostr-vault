import XCTest
@testable import MediaLogic

/// Editing a podcast show changes only what was edited (lost work, A4).
final class PodcastShowEditTests: XCTestCase {
    private let owner = String(repeating: "1", count: 64)
    private var tags: [[String]] { Self.make() }
    private let profile = #"{"name":"Streets","about":"Street music.","picture":"https://i/s.jpg","website":"https://a.example","nip05":"s@a.example","lud16":"s@a.example","fields":[["x","y"]]}"#

    private static func make() -> [[String]] {
        let owner = String(repeating: "1", count: 64), ana = String(repeating: "2", count: 64)
        return [["title", "Streets"], ["image", "https://i/s.jpg"], ["description", "Street music."],
                ["website", "https://a.example"], ["website", "https://b.example"], ["p", owner, "host"], ["p", ana, "cohost"],
                ["i", "podcast:guid:keep-me"], ["k", "podcast:guid"], ["t", "music"], ["t", "news"], ["language", "en"],
                ["alt", "Podcast: Streets"], ["funding", "https://f.example", "Help"]]
    }

    private var original: PodcastShowOriginal {
        .init(tags: tags, content: "", profile: .init(content: profile, tags: [["i", "github:s", "proof"]]))
    }

    /// The show the form hands over, as `PodcastShowEditorView.draft` builds it.
    private func form(_ o: PodcastShowOriginal, _ f: PodcastShowOriginal.Fields? = nil) -> PodcastEventBuilder.Show {
        let f = f ?? o.opened
        return .init(title: f.title, description: f.description, image: f.image.isEmpty ? nil : f.image,
                     websites: f.website.isEmpty ? [] : [f.website], owner: owner, guid: o.guid,
                     categories: f.category.isEmpty ? [] : [f.category], original: o)
    }

    private func json(_ s: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? NSDictionary)
    }

    func testSavingUnchangedKeepsEveryTagAndTheProfile() {
        XCTAssertEqual(PodcastEventBuilder.show(form(original)).tags, tags)
        let p = PodcastEventBuilder.profile(form(original))
        XCTAssertEqual(p.content, profile)
        XCTAssertEqual(p.tags, [["i", "github:s", "proof"]])
    }

    func testANewTitleChangesOnlyTheTitle() throws {
        var f = original.opened
        f.title = "Sand"
        let want = tags.map { $0 == ["title", "Streets"] ? ["title", "Sand"] : $0 == ["alt", "Podcast: Streets"] ? ["alt", "Podcast: Sand"] : $0 }
        XCTAssertEqual(PodcastEventBuilder.show(form(original, f)).tags, want)
        let body = try json(profile).mutableCopy() as! NSMutableDictionary
        body["name"] = "Sand"
        XCTAssertEqual(try json(PodcastEventBuilder.profile(form(original, f)).content), body)
    }

    func testWebsiteAndCategoryEditsLeaveTheOthers() {
        var f = original.opened
        f.website = "https://new.example"
        f.category = ""
        let want = tags.filter { $0 != ["t", "music"] }.map { $0 == ["website", "https://a.example"] ? ["website", "https://new.example"] : $0 }
        XCTAssertEqual(PodcastEventBuilder.show(form(original, f)).tags, want)
    }

    func testAShowWithoutAGuidIsNotGivenOne() {
        let bare = PodcastShowOriginal(tags: tags.filter { !["i", "k"].contains($0[0]) }, content: "")
        XCTAssertFalse(PodcastEventBuilder.show(form(bare)).tags.contains { $0[0] == "i" })
    }

    func testAnUnfinishedEditResumesOnTheNewestCopy() throws {
        var f = original.opened
        f.title = "Sand"
        let data = try JSONEncoder().encode(form(original, f))
        let draft = try JSONDecoder().decode(PodcastEventBuilder.Show.self, from: data)
        // Meanwhile another device changed the description.
        let newer = PodcastShowOriginal(tags: tags.map { $0[0] == "description" ? ["description", "Newer."] : $0 }, content: "",
                                        profile: original.profile)
        let r = newer.resuming(draft)
        XCTAssertEqual(r.fields.title, "Sand")
        XCTAssertEqual(r.fields.description, "Newer.")
        let out = PodcastEventBuilder.show(form(r.original, r.fields)).tags
        XCTAssertTrue(out.contains(["title", "Sand"]))
        XCTAssertTrue(out.contains(["description", "Newer."]))
        // The 10154 had landed but the profile hadn't: the retry still renames it.
        let landed = PodcastShowOriginal(tags: PodcastEventBuilder.show(form(original, f)).tags, content: "", profile: original.profile)
        let again = landed.resuming(draft)
        XCTAssertEqual(try json(PodcastEventBuilder.profile(form(again.original, again.fields)).content)["name"] as? String, "Sand")
    }

    func testAnOldDraftsBlanksAreNotEdits() {
        let old = PodcastEventBuilder.Show(title: "Sand", owner: owner, guid: "made-up")
        let r = original.resuming(old)
        XCTAssertEqual(r.fields, .init(title: "Sand", description: "Street music.", image: "https://i/s.jpg",
                                       website: "https://a.example", category: "music"))
        XCTAssertEqual(r.original.guid, "keep-me")
    }

    // MARK: - The show changed elsewhere while the form was open

    private func copy(_ tags: [[String]], at: Int64, name: String = "Streets") -> PodcastShowOriginal {
        .init(tags: tags, content: "", createdAt: at, profile: .init(content: #"{"name":"\#(name)"}"#, tags: [], createdAt: at))
    }

    func testASaveGoesOnTheNewestCopy() throws {
        let opened = copy(tags, at: 10)
        var f = opened.opened
        f.title = "Sand"
        let newer = copy(tags.map { $0[0] == "description" ? ["description", "Newer."] : $0 } + [["t", "city"]], at: 20)
        let d = newer.newest(with: opened).saving(form(opened, f))
        XCTAssertEqual(d.title, "Sand")
        XCTAssertEqual(d.guid, "keep-me")
        let want = newer.tags.map { $0 == ["title", "Streets"] ? ["title", "Sand"] : $0 == ["alt", "Podcast: Streets"] ? ["alt", "Podcast: Sand"] : $0 }
        XCTAssertEqual(PodcastEventBuilder.show(d).tags, want)
        // A failed send tried again still knows the one edit.
        XCTAssertEqual(PodcastEventBuilder.show(newer.saving(d)).tags, want)
    }

    func testAnOlderCopyFromARelayDoesNotWin() {
        let opened = copy(tags, at: 10, name: "Now")
        let stale = copy([["title", "Old name"]], at: 5, name: "Then")
        XCTAssertEqual(PodcastEventBuilder.show(stale.newest(with: opened).saving(form(opened))).tags, tags)
        XCTAssertEqual(PodcastEventBuilder.profile(stale.saving(form(opened))).content, #"{"name":"Now"}"#)
    }

    func testAnEditIsDatedAfterTheCopyItReplaces() throws {
        var show = copy(tags, at: 20)
        show.profile?.createdAt = 30
        XCTAssertEqual([10154, 0, 10002, 10063].map { show.replacedAt(kind: $0) }, [20, 30, nil, nil])
        let publish = try AppSource.part(of: "Services/Podcast/PodcastPublisher.swift", from: "static func publishShow(", to: "\n    }\n")
        XCTAssertEqual(publish.components(separatedBy: "newerThan: show.original?.replacedAt(kind: t.kind)").count - 1, 2, "with its own key, and as me")
        let sign = try AppSource.part(of: "Services/Podcast/ShowSigner.swift", from: "static func sign(kind", to: "\n    }\n")
        XCTAssertTrue(sign.contains("notBefore: base.map { $0 + 1 }"))
        let episode = try AppSource.part(of: "Services/Podcast/PodcastPublisher.swift", from: "static func publishEpisode(", to: "\n    }\n")
        XCTAssertFalse(episode.contains("newerThan"), "only show edits")
    }

    // MARK: - The same field changed on the newest copy too

    /// What a save sends after `edit`, with `newest` read again on Save.
    private func save(_ newest: PodcastShowOriginal, _ from: PodcastShowOriginal,
                      _ edit: (inout PodcastShowOriginal.Fields) -> Void) -> PodcastEventBuilder.Show {
        var f = from.opened
        edit(&f)
        return newest.newest(with: from).saving(form(from, f))
    }

    private func links(_ d: PodcastEventBuilder.Show, _ name: String = "website") -> [String] {
        PodcastEventBuilder.show(d).tags.filter { $0[0] == name }.map { $0[1] }
    }

    private func with(_ websites: [String], _ topics: [String] = ["music", "news"]) -> [[String]] {
        tags.filter { !["website", "t"].contains($0[0]) } + websites.map { ["website", $0] } + topics.map { ["t", $0] }
    }

    func testAnEditReplacesTheValueAnotherDeviceSet() {
        let opened = copy(with(["https://1", "https://b"]), at: 10)
        let newer = copy(with(["https://2", "https://b"], ["art", "news"]), at: 20)
        let d = save(newer, opened) { $0.website = "https://3"; $0.category = "city" }
        XCTAssertEqual(links(d), ["https://3", "https://b"])
        XCTAssertEqual(links(d, "t"), ["city", "news"])
        let cleared = save(newer, opened) { $0.website = "" }
        XCTAssertEqual(links(cleared), ["https://b"])
    }

    func testASecondWebsiteStaysWhenTheFirstWasRemovedElsewhere() {
        let opened = copy(with(["https://1", "https://b"]), at: 10), newer = copy(with(["https://b"]), at: 20)
        XCTAssertEqual(links(save(newer, opened) { $0.website = "https://3" }), ["https://3", "https://b"])
        XCTAssertEqual(links(save(newer, opened) { $0.website = "" }), ["https://b"])
    }

    func testTheEditedValueReadsBackFirst() {
        let opened = copy(with(["https://1", "https://b"]), at: 10), newer = copy(with(["https://2", "https://1"]), at: 20)
        XCTAssertEqual(links(save(newer, opened) { $0.website = "https://3" }), ["https://3", "https://2"])
        XCTAssertEqual(links(save(opened, opened) { $0.website = "https://b" }), ["https://b"])
    }

    /// The first try reached a relay, nothing confirmed it, and the form was changed again.
    func testChangingAFieldAgainAfterAnUnconfirmedTry() throws {
        let opened = copy(with(["https://1", "https://b"]), at: 10)
        let first = save(opened, opened) { $0.title = "Sand"; $0.website = "https://2"; $0.category = "" }
        let draft = try JSONDecoder().decode(PodcastEventBuilder.Show.self, from: JSONEncoder().encode(first))
        let landed = copy(PodcastEventBuilder.show(first).tags, at: 20, name: "Sand")
        for (title, site, topic) in [("Sane", "https://3", "city"), ("Streets", "https://1", "music")] {
            var again = draft
            again.title = title
            again.websites = [site]
            again.categories = [topic]
            let d = landed.newest(with: try XCTUnwrap(draft.original)).saving(again)
            XCTAssertEqual(links(d), [site, "https://b"])
            XCTAssertEqual(links(d, "t"), [topic, "news"])
            XCTAssertEqual(links(d, "title"), [title])
            XCTAssertEqual(links(d, "alt"), ["Podcast: \(title)"])
            XCTAssertEqual(try json(PodcastEventBuilder.profile(d).content)["name"] as? String, title)
        }
        // The same edit again changes nothing more.
        XCTAssertEqual(PodcastEventBuilder.show(landed.saving(draft)).tags, landed.tags)
    }
}
