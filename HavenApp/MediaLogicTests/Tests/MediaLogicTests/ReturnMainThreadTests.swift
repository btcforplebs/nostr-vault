import XCTest

/// Tidy's 118 return review: nothing on the return path makes main wait on
/// the feed processing queue, and the wind-down background task never leaks.
final class ReturnMainThreadTests: XCTestCase {
    private func src(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../").standardized
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Item 1: the EOSE finish drains on processingQueue and applies in one
    /// main hop, notes first, then the loading flags.
    func testFeedFinishNeverWaitsOnProcessingQueue() throws {
        let batching = try src("HavenApp/Services/Feed/FeedService+NoteBatching.swift")
        XCTAssertFalse(batching.contains("processingQueue.sync"))
        XCTAssertFalse(batching.contains("drainBackgroundBuffers"))
        let finish = try XCTUnwrap(batching.range(of: "private func finishFeedLoad"))
        let body = String(batching[finish.lowerBound...].prefix(1200))
        let apply = try XCTUnwrap(body.range(of: "self.applySnapshot(snap)"))
        let flush = try XCTUnwrap(body.range(of: "self.flushNoteBuffer()"))
        let guardCount = try XCTUnwrap(body.range(of: "guard self.eoseCount >= totalRelays"))
        let flags = try XCTUnwrap(body.range(of: "self.publishFeedLoaded()"))
        XCTAssertLessThan(apply.lowerBound, flush.lowerBound)
        XCTAssertLessThan(flush.lowerBound, guardCount.lowerBound)
        XCTAssertLessThan(guardCount.lowerBound, flags.lowerBound)
    }

    /// Item 2: an open wind-down task is ended before a new one starts and
    /// on willEnterForeground, not only on didBecomeActive.
    func testWindDownTaskIsEndedBeforeBeginAndOnForeground() throws {
        let scene = try src("HavenApp-iOS/SceneDelegate.swift")
        let begin = try XCTUnwrap(scene.range(of: "beginBackgroundTask(withName: \"relay-wind-down\")"))
        let before = scene[..<begin.lowerBound]
        let lastEnd = try XCTUnwrap(before.range(of: "endBackgroundTask()", options: .backwards))
        XCTAssertFalse(scene[lastEnd.upperBound..<begin.lowerBound].contains("func "),
                       "endBackgroundTask() must run in the same function, just before begin")
        let fg = try XCTUnwrap(scene.range(of: "func sceneWillEnterForeground"))
        let fgBody = String(scene[fg.upperBound...].prefix(600))
        XCTAssertTrue(fgBody.contains("endBackgroundTask()"))
    }
}
