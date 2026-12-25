import XCTest
@testable import MediaLogic

@MainActor
final class NewAccountProfileTests: XCTestCase {
    private var log: [String] = []
    private var sent: [[String: String]] = []
    private var clock: Int64 = 100

    private func setup(uploads: Bool = true, latest: String? = nil, signs: Bool = true) -> NewAccountProfile {
        NewAccountProfile(
            upload: { _ in
                self.log.append("upload")
                guard uploads else { throw URLError(.notConnectedToInternet) }
                return URL(string: "https://media.example/photo.jpg")!
            },
            latest: { latest },
            send: { profile in
                guard signs else { return nil }
                self.log.append("send")
                self.sent.append(profile.compactMapValues { $0 as? String })
                return self.clock
            },
            photoFailed: { self.log.append("failed") },
            now: { self.clock += 1; return self.clock })
    }

    func testTheNameDoesNotWaitForThePhoto() async {
        await setup().publish(name: "Sam", photo: Data([1]))
        XCTAssertEqual(log, ["send", "upload", "send"])
        XCTAssertEqual(sent.first, ["name": "Sam", "display_name": "Sam"])
        XCTAssertEqual(sent.last, ["name": "Sam", "display_name": "Sam", "picture": "https://media.example/photo.jpg"])
    }

    func testAPhotoThatDoesNotUploadIsSaidAndTheNameStays() async {
        await setup(uploads: false).publish(name: "Sam", photo: Data([1]))
        XCTAssertEqual(log, ["send", "upload", "failed"])
    }

    func testAPhotoThatIsNotSignedIsSaid() async {
        await setup(signs: false).publish(name: "", photo: Data([1]))
        XCTAssertEqual(log, ["upload", "failed"])
    }

    /// Edited while the photo went up.
    func testAnEditMadeMeanwhileIsKept() async {
        await setup(latest: #"{"name":"Samantha","about":"hi"}"#).publish(name: "Sam", photo: Data([1]))
        XCTAssertEqual(sent.last, ["name": "Samantha", "about": "hi", "picture": "https://media.example/photo.jpg"])
        sent = []
        await setup(latest: #"{"name":"Sam","picture":"https://media.example/other.jpg"}"#).publish(name: "Sam", photo: Data([1]))
        XCTAssertEqual(sent.count, 1, "the photo picked since stays")
    }

    func testTheSecondProfileIsDatedLater() async {
        var dates: [Int64] = []
        var profile = setup()
        var ticks = 0
        profile.now = { ticks += 1; if ticks > 2 { self.clock = 101 }; return self.clock }
        let send = profile.send
        profile.send = { let at = await send($0); at.map { dates.append($0) }; return at }
        await profile.publish(name: "Sam", photo: Data([1]))
        XCTAssertEqual(dates, [100, 101])
    }

    func testNothingToSay() async {
        await setup().publish(name: "", photo: nil)
        XCTAssertEqual(log, [])
        await setup().publish(name: "Sam", photo: nil)
        XCTAssertEqual(log, ["send"])
    }
}
