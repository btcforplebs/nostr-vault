import XCTest
@testable import MediaLogic

/// A post, message or profile only carries a media link everyone can open.
/// Home servers still get their copy.
final class PublicMediaLinkTests: XCTestCase {
    private let mesh = "http://npub1\(String(repeating: "q", count: 58)).fips:3355"

    func testHomeAndMeshLinksDontOpenForEveryone() {
        for link in ["http://127.0.0.1:3355/a", "https://localhost:3355/a", "https://192.168.1.20:3355/a", "https://10.0.0.4/a",
                     "https://100.90.1.2/a", "https://vault.local/a", "https://vault.lan/a", "https://vault/a", "https://mac.tail1.ts.net/a",
                     "https://[fd00::1]/a", "\(mesh)/a", "https://vault.fips./a", "file:///a"] {
            XCTAssertFalse(PublicMediaLink.opensForEveryone(URL(string: link)!), link)
        }
        for link in ["https://media.example/a.jpg", "https://vault.example.org/a", "https://10.example.com/a", "https://8.8.8.8/a"] {
            XCTAssertTrue(PublicMediaLink.opensForEveryone(URL(string: link)!), link)
        }
        XCTAssertEqual(PublicMediaLink.publicServers(["https://vault.local", "https://media.example", mesh, "", "https://vault.example.org"]),
                       ["https://media.example", "https://vault.example.org"])
    }

    func testTheFirstPublicLinkWinsAndHomeGetsItsCopy() async {
        let servers = ["https://vault.local", mesh, "https://media.example"]
        let copies = PublicMediaLink.Copies()
        let link = await PublicMediaLink.first(servers: servers, copies: copies) { _, server in
            if server == "https://media.example" { try? await Task.sleep(nanoseconds: 100_000_000) }
            return URL(string: "\(server)/a")
        }
        XCTAssertEqual(link?.host, "media.example")
        XCTAssertEqual(copies.missing(from: servers), [])
    }

    func testAHomeCopyAloneIsNoLinkAndIsNotSentAgain() async {
        let servers = ["https://media.example", "https://vault.local", "https://asleep.local"]
        let copies = PublicMediaLink.Copies()
        let link = await PublicMediaLink.first(servers: servers, copies: copies) { _, server in
            server == "https://vault.local" ? URL(string: "\(server)/a") : nil
        }
        XCTAssertNil(link)
        XCTAssertEqual(copies.missing(from: servers), ["https://media.example", "https://asleep.local"])
    }

    func testAPublicServersHomeLinkDoesntCount() async {
        let link = await PublicMediaLink.first(servers: ["https://media.example"]) { _, _ in URL(string: "http://192.168.1.20:3355/a") }
        XCTAssertNil(link)
    }

    func testAVaultPickWithAHomeLinkGoesUp() async {
        for link in ["https://vault.local/a.jpg", "\(mesh)/a.jpg", "https://192.168.1.20/a.jpg"] {
            let goes = await VaultPick.mustGoUp(link: URL(string: link)!) { XCTFail("no need to ask"); return .present }
            XCTAssertTrue(goes, link)
        }
    }

    /// A post left waiting by an older version, one photo already at home.
    func testAWaitingPostUploadsAHomeLinkAgain() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        var post = QueuedMediaPost(accountNpub: "npub1me", body: "hi", media: [
            .init(sha256: a, url: "https://192.168.1.20:3355/\(a).jpg"), .init(sha256: b, url: "https://media.example/\(b).jpg"),
            .init(url: "\(mesh)/\(b).jpg"), .init(sha256: b),
        ], baseTags: [])
        post.dropHomeLinks()
        XCTAssertEqual(post.media.map(\.url), [nil, "https://media.example/\(b).jpg", nil, nil])
        XCTAssertEqual(post.media.map(\.sha256), [a, b, b, b])
        XCTAssertNil(post.assembled(), "it waits, and doesn't go out with a home link")
        for index in post.media.indices { post.media[index].url = "https://media.example/\(index)" }
        XCTAssertFalse(try XCTUnwrap(post.assembled()).content.contains("192.168"))
    }

    /// Every place that puts a server's answer in front of others asks.
    func testTheAppAsksBeforeUsingALink() throws {
        let uploads = try source("Services/Blossom/BlossomService+Mirroring.swift")
        XCTAssertTrue(uploads.contains("await PublicMediaLink.first(servers: mirrors, copies: copies"))
        XCTAssertTrue(uploads.contains("mirrors: missed, authBase64: auth"), "the second try skips servers that have the file")
        XCTAssertTrue(uploads.contains("if askFirst.contains(mirrorURL), await self.checkPresence("), "asked in its own upload")
        XCTAssertTrue(try source("Services/MediaPostQueue.swift").contains("post.dropHomeLinks()\n        let blossom"))
        XCTAssertTrue(try source("Services/MediaPostQueue.swift").contains("PublicMediaLink.publicServers(ConfigService.shared.config.activeBlossomMirrors)"))
        XCTAssertTrue(try source("Models/ChatHostedMedia.swift").contains("!PublicMediaLink.opensForEveryone(item.url)"))
        XCTAssertTrue(try source("Services/Audio/AudioPublishService.swift").contains("guard PublicMediaLink.opensForEveryone(url)"))
        XCTAssertFalse(try source("Views/Live/LiveChatAttachMenu.swift").contains("onLink(item.shareURL"))
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
