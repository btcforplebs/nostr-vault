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
}
