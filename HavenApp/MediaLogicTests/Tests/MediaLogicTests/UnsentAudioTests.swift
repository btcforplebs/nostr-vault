import XCTest
@testable import MediaLogic

/// Publishing audio: nothing typed is dropped without asking, and "out" means a relay took it.
final class UnsentAudioTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testTheSheetAsksBeforeDroppingWork() throws {
        let sheet = try source("Views/Audio/Publish/AudioPublishSheet.swift")
        XCTAssertTrue(sheet.contains(".asksBeforeClosing($leaving, title: \"Discard what you haven't published?\", changed: hasWork)"))
        XCTAssertTrue(sheet.contains("Button(\"Close\") { leave { dismiss() } }"))
        XCTAssertEqual(sheet.components(separatedBy: "in leave { edit {").count - 1, 3, "every way out of Yours asks")
        for path in ["Views/Audio/Publish/NewSongView.swift", "Views/Audio/Publish/AlbumPublishForm.swift",
                     "Views/Podcasts/Publish/PodcastNewEpisodeView.swift"] {
            XCTAssertTrue(try source(path).contains(".preference(key: UnsentAudioWork.self, value: hasWork)"), path)
        }
    }

    func testOutMeansARelayTookIt() throws {
        let publisher = try source("Services/Podcast/PodcastPublisher.swift")
        let start = try XCTUnwrap(publisher.range(of: "static func publishEpisode("))
        let end = try XCTUnwrap(publisher.range(of: "static func publishSong("))
        XCTAssertEqual(publisher[start.upperBound..<end.lowerBound]
            .components(separatedBy: "guard await ok.outcome() == .accepted").count - 1, 2, "the episode, and taking one back")
        XCTAssertTrue(try source("Services/Audio/OwnAudioLibrary.swift").contains("guard await ok.outcome() == .accepted"))
    }

    /// A second try after no answer must not make a second song or episode.
    func testASecondTryIsTheSameSongOrEpisode() throws {
        XCTAssertTrue(try source("Views/Audio/Publish/NewSongView.swift").contains(".init(d: newD, "))
        XCTAssertTrue(try source("Views/Podcasts/Publish/PodcastNewEpisodeView.swift").contains("guid: guid)"))
    }

    /// An episode event replaces nothing, so a retry must send the same one.
    func testARetryNeverMakesASecondEpisode() throws {
        let show = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
        let audio = PublishedAudio(urls: ["https://x.example/a.mp3"], mime: "audio/mpeg",
                                   sha256: String(repeating: "c", count: 64), size: 1, duration: 60)
        let first = PodcastEventBuilder.Episode(title: "One", audio: audio, publishedAt: 100, guid: "g")
        var later = first
        later.publishedAt = 160
        XCTAssertEqual(ShowPublishFlow.nextTry(sent: nil, sentShow: "", now: first, show: show), .sign)
        XCTAssertEqual(ShowPublishFlow.nextTry(sent: first, sentShow: show, now: later, show: show.uppercased()), .resend)
        XCTAssertEqual(ShowPublishFlow.nextTry(sent: first, sentShow: show, now: later, show: other), .replace)
        for change in [{ $0.title = "Two" }, { $0.notes = "n" }, { $0.description = "d" }, { $0.image = "https://x.example/i.jpg" }]
            as [(inout PodcastEventBuilder.Episode) -> Void] {
            var edited = later
            change(&edited)
            XCTAssertEqual(ShowPublishFlow.nextTry(sent: first, sentShow: show, now: edited, show: show), .replace)
        }
    }

    func testTakingAnEpisodeBackIsAllowedForTheShowKey() {
        let show = String(repeating: "a", count: 64), owner = String(repeating: "b", count: 64)
        let id = String(repeating: "1", count: 64)
        XCTAssertNil(ShowKeyRules.refusal(kind: 5, tags: ShowPublishFlow.takeBackTags(eventId: id), show: show, owner: owner,
                                          signedIds: [id], safe: true))
    }

    func testAChangedOrDiscardedEpisodeTakesTheFirstOneBack() throws {
        let publisher = try source("Services/Podcast/PodcastPublisher.swift")
        XCTAssertTrue(publisher.contains("case .replace:\n            try await takeBack(attempt, nostr: nostr)\n            fallthrough"))
        XCTAssertTrue(publisher.contains("send(sent.event, nostr: nostr, onRelayResult: ok.record)"))
        let form = try source("Views/Podcasts/Publish/PodcastNewEpisodeView.swift")
        XCTAssertTrue(form.contains("if !attempt.publishing { Self.takeBack(attempt) }"))
        XCTAssertTrue(form.contains("if attempt.discarded { Self.takeBack(attempt) }"))
    }

    /// Reading the list and signing it both take a while; the account can change meanwhile.
    func testAShowListIsOnlySignedByItsOwnAccount() throws {
        let publisher = try source("Services/Podcast/PodcastPublisher.swift")
        let start = try XCTUnwrap(publisher.range(of: "static func publishOwnerLists("))
        let end = try XCTUnwrap(publisher.range(of: "private static func signAsOwner("))
        let lists = publisher[start.lowerBound..<end.lowerBound]
        XCTAssertTrue(lists.contains("signAsOwner(t, owner: owner.lowercased(), nostr: nostr, newerThan: current.newestAt)"))
        XCTAssertFalse(lists.contains("ModePostPublisher.publish("), "that signs as whichever account is active")
        XCTAssertTrue(publisher.contains("publishOwnerLists(shows: shows, replacing: current, owner: owner, nostr: nostr)"))
        let page = try source("Views/Podcasts/Publish/PodcastManageShowPage.swift")
        XCTAssertTrue(page.contains("let owner = owner, asMe = asMe\n        Task {"), "fixed at the tap")
    }

    func testAGroupChatIsFoundByAMembersName() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        XCTAssertEqual(DMRoom.members(DMRoom.id([a, b])), [a, b])
        XCTAssertEqual(DMRoom.members(a), [a])
        XCTAssertTrue(try source("Views/DM/DMSearchResultsList.swift")
            .contains("DMRoom.members(conversation.id).compactMap { profiles[$0] }"))
    }
}
