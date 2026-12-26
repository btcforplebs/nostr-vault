import SwiftUI
import XCTest
@testable import MediaLogic

/// Audio in a message: a row with a play button for a linked file, one on a
/// song's or podcast's card, and nothing loaded or played before a tap.
@MainActor
final class MessageAudioTests: XCTestCase {
    private typealias F = MessageLinkFixtures

    private func audio(_ text: String) -> [String] {
        MessageLinks.split(text).items.compactMap { if case .audio(let url) = $0 { return url } else { return nil } }
    }

    func testEveryAudioTypeIsARow() {
        for ext in ["mp3", "m4a", "ogg", "wav", "flac", "MP3", "Flac"] {
            let url = "https://a.example/song.\(ext)"
            XCTAssertEqual(audio("Hear \(url)."), [url])
            XCTAssertEqual(audio("(\(url))"), [url])
            XCTAssertEqual(audio(url + "?a=1#t=2"), [url + "?a=1#t=2"])
            XCTAssertEqual(MessagePreview.text(url), "Audio")
        }
        let twice = MessageLinks.split("a https://a.example/a.mp3 b https://a.example/a.mp3")
        XCTAssertEqual(twice.text, "a b")
        XCTAssertEqual(twice.items.count, 1)
    }

    func testOtherLinksStayLinks() {
        for text in ["https://a.example/mp3", "https://a.example/?f=a.mp3", "https://wavlake.com/track/1", "https://youtu.be/abc", "song.mp3",
                     "a.example/song.mp3", "ftp://a.example/a.mp3"] {
            XCTAssertEqual(audio(text), [], text)
            XCTAssertEqual(MessageLinks.split(text).text, text)
        }
    }

    func testPastTheTenthItStaysALink() {
        let urls = (0..<11).map { "https://a.example/\($0).mp3" }
        let parsed = MessageLinks.split(urls.joined(separator: " "))
        XCTAssertEqual(parsed.items.count, 10)
        XCTAssertEqual(parsed.text, urls[10])
        XCTAssertEqual(MessageLinks.attributed(parsed.text, names: [:]).runs.compactMap(\.link), [URL(string: urls[10])!])
    }

    func testTheRowIsOneHeight() {
        for scale in [0.85, 1, 1.4] as [CGFloat] {
            func height(_ detail: String, _ playing: Bool) -> CGFloat {
                NSHostingController(rootView: MessageAudioFace(detail: detail, playing: playing, tint: .orange,
                                                               font: { .system(size: $0 * scale, weight: $1) }))
                    .sizeThatFits(in: CGSize(width: 200, height: 1000)).height
            }
            let first = height("a.example", false)
            XCTAssertGreaterThanOrEqual(first, 40)
            for detail in ["", "Loading…", String(repeating: "very.long.", count: 30)] {
                for playing in [true, false] { XCTAssertEqual(height(detail, playing), first) }
            }
        }
    }

    // MARK: - Songs and podcasts

    private func post(_ kind: Int = 30054, _ tags: [[String]]) -> MessageLinkPost {
        MessageLinkPost(id: F.postID, pubkey: F.alice, kind: kind, createdAt: 1_700_000_000, tags: tags, content: "")
    }

    func testWhichLinksHaveAPlayButton() {
        for kind in [36787, 31337, 30054] { XCTAssertTrue(MessageLinks.plays(label: MessageLinks.label(kind: kind))) }
        for kind in [1, 30023, 30311, 39000, 9999] { XCTAssertFalse(MessageLinks.plays(label: MessageLinks.label(kind: kind))) }
    }

    func testAnEpisodePlaysAsFromTheFeed() {
        let episode = post(30054, [["d", "one"], ["title", "One"], ["audio", "https://a.example/1.mp3"]]).episode(show: "The show")
        XCTAssertEqual(episode?.audioURL.absoluteString, "https://a.example/1.mp3")
        XCTAssertEqual(episode?.title, "One")
        XCTAssertEqual(episode?.showTitle, "The show")
        XCTAssertEqual(episode?.playerID, "podcast:nostr:" + F.postID, "the feed's own id keeps its place")
        XCTAssertNil(post(30054, [["title", "One"]]).episode(show: nil))
        XCTAssertNil(post(30054, [["audio", "file:///x.mp3"]]).episode(show: nil))
        XCTAssertNil(post(1, [["audio", "https://a.example/1.mp3"]]).episode(show: nil))
    }

    func testOnlyTheTapPlays() {
        let song = post(36787, [])
        var wish = PlayWhenHere()
        XCTAssertNil(wish.settle(.filled(song), hidden: false), "it came in by itself")
        wish.tapped(plays: true)
        XCTAssertNil(wish.settle(.loading, hidden: false))
        XCTAssertEqual(wish.settle(.filled(song), hidden: false), song)
        XCTAssertNil(wish.settle(.filled(song), hidden: false), "once")
        for ends in [MessageLinkLoader.State.idle, .notFound, .notOnAuthorRelays, .deleted] {
            wish.tapped(plays: true)
            XCTAssertNil(wish.settle(ends, hidden: false))
            XCTAssertNil(wish.settle(.filled(song), hidden: false), "a later find is not the tap")
        }
        wish.tapped(plays: true)
        XCTAssertNil(wish.settle(.filled(song), hidden: true), "a hidden post never plays")
        XCTAssertNil(wish.settle(.filled(song), hidden: false))
        wish.tapped(plays: false)
        XCTAssertNil(wish.settle(.filled(song), hidden: false))
        wish.tapped(plays: true)
        wish.leave()
        XCTAssertNil(wish.settle(.filled(song), hidden: false), "the card left the screen")
    }

    // MARK: - Source

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("HavenApp/Views/DM/" + path), encoding: .utf8)
    }

    /// The player is only ever told to play in the tap.
    func testARowOnlyActsOnATap() throws {
        let row = try source("MessageAudioRow.swift")
        XCTAssertEqual(row.components(separatedBy: ".play(").count - 1, 1)
        XCTAssertGreaterThan(try XCTUnwrap(row.range(of: ".play(")).lowerBound, try XCTUnwrap(row.range(of: "private func tap()")).lowerBound)
        for loads in ["onAppear", ".task", "AVURLAsset", "AVPlayer", "URLSession", "@ObservedObject", "AsyncImage"] {
            XCTAssertFalse(row.contains(loads), loads)
            XCTAssertFalse(try source("MessageAudioFace.swift").contains(loads), loads)
        }
    }

    func testAHiddenCardNeverPlays() throws {
        let card = try source("MessageLinkCard.swift")
        XCTAssertTrue(card.contains("playWhenHere.settle(entry.state, hidden: hidden != nil)"))
        XCTAssertTrue(card.contains(".onDisappear { playWhenHere.leave() }"))
        XCTAssertEqual(card.components(separatedBy: "play(post)").count - 1, 2, "a tap, and the tap that had to load first")
    }
}
