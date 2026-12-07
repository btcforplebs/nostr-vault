import XCTest
@testable import MediaLogic

final class YouTubeLinkTests: XCTestCase {
    private func id(_ s: String) -> String? { YouTubeLink.videoId(from: URL(string: s)!) }

    func testEveryLinkFormGivesTheId() {
        let forms = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
            "https://m.youtube.com/watch?feature=share&v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RD",
            "https://youtu.be/dQw4w9WgXcQ",
            "https://youtu.be/dQw4w9WgXcQ?si=abc",
            "https://www.youtube.com/shorts/dQw4w9WgXcQ",
            "https://www.youtube.com/live/dQw4w9WgXcQ?feature=shared",
            "https://www.youtube.com/embed/dQw4w9WgXcQ",
            "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ",
            "http://www.youtube.com/watch?v=dQw4w9WgXcQ",
        ]
        for form in forms { XCTAssertEqual(id(form), "dQw4w9WgXcQ", form) }
    }

    func testNonVideoLinksAreNotYouTube() {
        let others = [
            "https://www.youtube.com/@channel",
            "https://www.youtube.com/watch?v=short",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ!",
            "https://youtu.be/",
            "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
            "https://youtube.com.evil.example/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/playlist?list=PL123",
            "ftp://youtu.be/dQw4w9WgXcQ",
        ]
        for other in others { XCTAssertNil(id(other), other) }
    }

    func testShortsAndUrls() {
        XCTAssertTrue(YouTubeLink.isShort(URL(string: "https://youtube.com/shorts/dQw4w9WgXcQ")!))
        XCTAssertFalse(YouTubeLink.isShort(URL(string: "https://youtu.be/dQw4w9WgXcQ")!))
        XCTAssertEqual(YouTubeLink.thumbnailURL(videoId: "dQw4w9WgXcQ").absoluteString,
                       "https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg")
        XCTAssertEqual(YouTubeLink.oEmbedURL(videoId: "dQw4w9WgXcQ").absoluteString,
                       "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v%3DdQw4w9WgXcQ&format=json")
    }

    func testOEmbedParse() {
        let json = #"{"title":"  Never Gonna Give You Up ","author_name":"Rick Astley","thumbnail_url":"https://i.ytimg.com/vi/x/hqdefault.jpg"}"#
        let parsed = YouTubeLink.parseOEmbed(Data(json.utf8))
        XCTAssertEqual(parsed?.title, "Never Gonna Give You Up")
        XCTAssertEqual(parsed?.author, "Rick Astley")
        XCTAssertNil(YouTubeLink.parseOEmbed(Data(#"{"title":""}"#.utf8)))
        XCTAssertNil(YouTubeLink.parseOEmbed(Data("<html>".utf8)))
        XCTAssertNil(YouTubeLink.parseOEmbed(Data(#"{"title":"x","author_name":""}"#.utf8))?.author)
    }
}

final class PrivateHostGuardTests: XCTestCase {
    private func allows(_ s: String) -> Bool { PrivateHostGuard.allows(URL(string: s)!) }

    func testPublicHostsPass() {
        for s in ["https://example.com/a", "http://news.ycombinator.com", "https://8.8.8.8/",
                  "https://[2606:4700:4700::1111]/", "https://172.32.0.1/", "https://100.128.0.1/"] {
            XCTAssertTrue(allows(s), s)
        }
    }

    func testLoopbackLanAndLocalNamesAreBlocked() {
        let blocked = [
            "http://localhost:4869/", "https://LOCALHOST/", "http://relay.localhost/",
            "http://127.0.0.1:4869/", "http://127.9.9.9/", "http://0.0.0.0/",
            "http://10.0.0.5/", "http://172.16.0.1/", "http://172.31.255.255/",
            "http://192.168.1.1/admin", "http://169.254.169.254/latest/meta-data",
            "http://100.64.0.1/", "http://224.0.0.1/",
            "http://[::1]/", "http://[::]/", "http://[fe80::1]/", "http://[fd12:3456::1]/",
            "http://[::ffff:127.0.0.1]/", "http://[::ffff:192.168.0.1]/",
            "http://printer.local/", "http://nas.lan/", "http://box.home.arpa/",
            "http://router/", "http://abc.fips/",
            "file:///etc/passwd", "javascript:alert(1)",
        ]
        for s in blocked { XCTAssertFalse(allows(s), s) }
    }

    func testInternalBytes() {
        XCTAssertTrue(PrivateHostGuard.isInternal([127, 0, 0, 1]))
        XCTAssertFalse(PrivateHostGuard.isInternal([1, 1, 1, 1]))
        XCTAssertTrue(PrivateHostGuard.isInternal([1, 2, 3]))
    }

    /// No network: an IP literal goes through getaddrinfo without DNS.
    func testResolveRefusesShortLoopbackForms() {
        XCTAssertFalse(PrivateHostGuard.resolvesPublic("127.1"))
        XCTAssertFalse(PrivateHostGuard.resolvesPublic("127.0.0.1"))
        XCTAssertTrue(PrivateHostGuard.resolvesPublic("8.8.8.8"))
    }
}
