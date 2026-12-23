import XCTest
@testable import MediaLogic

/// The account's list of shows (10064/10164): never another account's, and
/// never written over a copy this device didn't see.
final class PodcastOwnerListTests: XCTestCase {
    private let publisher = "Services/Podcast/PodcastPublisher.swift"

    // MARK: - The right account

    func testTheListIsOnlySignedAsItsOwner() throws {
        let write = try AppSource.part(of: publisher, from: "static func publishOwnerLists(", to: "\n    }\n")
        XCTAssertTrue(write.contains("owner: String"), "the caller names whose list it is")
        XCTAssertTrue(write.contains("signAsOwner("))
        XCTAssertFalse(write.contains("ModePostPublisher.publish("), "nothing signs as whoever is active")
        let sign = try AppSource.part(of: publisher, from: "private static func signAsOwner(", to: "\n    }\n")
        XCTAssertTrue(sign.contains("guard lock.hex.lowercased() == owner else { throw PublishError.show(.accountChanged) }"))
        XCTAssertTrue(sign.contains("lockedTo: lock"), "checked again once signed")
    }

    func testRemoveTakesTheAccountAtTheTap() throws {
        let remove = try AppSource.part(of: "Views/Podcasts/Publish/PodcastManageShowPage.swift", from: "private func remove()", to: "\n    }\n")
        let taken = try XCTUnwrap(remove.range(of: "let owner = owner")), task = try XCTUnwrap(remove.range(of: "Task {"))
        XCTAssertLessThan(taken.lowerBound, task.lowerBound)
    }
}
