import XCTest
@testable import MediaLogic

/// Tom's Feed tab lifecycle review (RESEARCH NV_CRASH_FEEDTAB_LIFECYCLE
/// 2026-12-16): what the app lets go of on background and memory warning,
/// the mute-list race, the background tasks, and the launch migration.
final class FeedLifecycleTrimTests: XCTestCase {
    private func src(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../").standardized
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func body(of function: String, in source: String, length: Int = 900) throws -> String {
        let start = try XCTUnwrap(source.range(of: function), "missing \(function)")
        return String(source[start.lowerBound...].prefix(length))
    }

    // MARK: - FeedMemoryTrim (pure)

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    func testKeepsNewestFreshCopies() {
        let kept = FeedMemoryTrim.modeCacheKeysToKeep(
            capturedAt: ["a|Global": ago(60), "a|Following": ago(10), "a|Media|0": ago(30), "a|Articles|0": ago(120)],
            now: now, keep: 2, maxAge: { _ in 15 * 60 })
        XCTAssertEqual(kept, ["a|Following", "a|Media|0"])
    }

    func testStaleCopyGoesEvenUnderTheCap() {
        let kept = FeedMemoryTrim.modeCacheKeysToKeep(
            capturedAt: ["a|Global": ago(16 * 60), "a|Following": ago(10)],
            now: now, keep: 3, maxAge: { _ in 15 * 60 })
        XCTAssertEqual(kept, ["a|Following"])
    }

    func testPerKeyAgeLimit() {
        // A persisted feed lives a day, the rest 15 minutes.
        let kept = FeedMemoryTrim.modeCacheKeysToKeep(
            capturedAt: ["a|Discovery": ago(3600), "a|Global": ago(3600)],
            now: now, keep: 3,
            maxAge: { FeedSpeedPolicy.modeCacheMaxAge(persisted: FeedMemoryTrim.feedName(inModeCacheKey: $0).map(FeedSpeedPolicy.persistsModeCache) ?? false) })
        XCTAssertEqual(kept, ["a|Discovery"])
    }

    func testKeepZeroDropsAll() {
        XCTAssertTrue(FeedMemoryTrim.modeCacheKeysToKeep(
            capturedAt: ["a|Following": ago(1)], now: now, keep: 0, maxAge: { _ in 900 }).isEmpty)
    }

    func testTieOnAgeIsStable() {
        for _ in 0..<20 {
            let kept = FeedMemoryTrim.modeCacheKeysToKeep(
                capturedAt: ["a|B": ago(5), "a|A": ago(5), "a|C": ago(5)], now: now, keep: 1, maxAge: { _ in 900 })
            XCTAssertEqual(kept, ["a|A"])
        }
    }

    func testFeedNameInKey() {
        XCTAssertEqual(FeedMemoryTrim.feedName(inModeCacheKey: "npub1x|Discover"), "Discover")
        XCTAssertEqual(FeedMemoryTrim.feedName(inModeCacheKey: "|Media|2"), "Media")
        XCTAssertNil(FeedMemoryTrim.feedName(inModeCacheKey: "nobar"))
    }

    func testAccountSnapshotsKeepOnlyCurrent() {
        XCTAssertEqual(Set(FeedMemoryTrim.accountSnapshotKeysToDrop(["npub1a", "npub1b", ""], current: "npub1a")),
                       ["npub1b", ""])
        XCTAssertEqual(FeedMemoryTrim.accountSnapshotKeysToDrop(["npub1a"], current: "npub1a"), [])
    }

    // MARK: - Wiring (source)

    /// #1: backgrounding empties the media engine's sized feed photos too.
    func testBackgroundingFreesFeedPhotoCache() throws {
        let memory = try src("HavenApp/Services/MediaCache/MediaCacheService+MemoryCache.swift")
        let background = try body(of: "func handleBackgrounding()", in: memory, length: 700)
        XCTAssertTrue(background.contains("MediaPixelStore.shared.handleMemoryPressure()"))
    }

    /// #2: FeedService answers memory warnings and backgrounding.
    func testFeedServiceTrimsOnMemoryWarningAndBackground() throws {
        let feed = try src("HavenApp/Services/FeedService.swift")
        let warning = try body(of: "UIApplication.didReceiveMemoryWarningNotification", in: feed, length: 200)
        XCTAssertTrue(warning.contains("trimForMemoryWarning()"))
        let background = try body(of: "UIApplication.didEnterBackgroundNotification", in: feed, length: 200)
        XCTAssertTrue(background.contains("trimForBackground()"))

        let modeCache = try src("HavenApp/Services/Feed/FeedService+ModeCache.swift")
        let onBackground = try body(of: "func trimForBackground()", in: modeCache, length: 200)
        XCTAssertTrue(onBackground.contains("trimModeCaches(keep: FeedMemoryTrim.backgroundModeCacheKeep)"))
        XCTAssertTrue(onBackground.contains("trimAccountSnapshots()"))
        let onWarning = try body(of: "func trimForMemoryWarning()", in: modeCache, length: 200)
        XCTAssertTrue(onWarning.contains("trimModeCaches(keep: 0)"))
        XCTAssertTrue(onWarning.contains("trimAccountSnapshots()"))
    }

    /// A trimmed account comes back from its disk snapshot: written whole.
    func testDiskSnapshotWriteIsAtomic() throws {
        let snaps = try src("HavenApp/Services/Feed/FeedService+Snapshots.swift")
        XCTAssertTrue(snaps.contains("diskSnapshotURL(forKey: key), options: .atomic)"))
    }

    /// A disk snapshot holds no parent notes and no contact-load flag, so
    /// applying one must clear both rather than keep the last account's.
    func testDiskSnapshotClearsParentsAndContactLoadFlag() throws {
        let snaps = try src("HavenApp/Services/Feed/FeedService+Snapshots.swift")
        let apply = try body(of: "func applyDiskSnapshot(forKey", in: snaps, length: 2600)
        let end = try XCTUnwrap(apply.range(of: "return true"), "applyDiskSnapshot end")
        let fn = apply[..<end.lowerBound]
        XCTAssertTrue(fn.contains("if !parentNotesCache.isEmpty { parentNotesCache.removeAll() }"))
        XCTAssertTrue(fn.contains("bgAccumulator.resetParentFetchClaims()"))
        XCTAssertTrue(fn.contains("if hasAttemptedContactLoad { hasAttemptedContactLoad = false }"))
    }

    /// Neither snapshot carries thread replies, note lookups or Popular's
    /// scores, so both restores (and the cold load) must drop the last
    /// account's. Source check: FeedService is not in this package.
    func testEveryAccountChangeDropsNoteLookupState() throws {
        let snaps = try src("HavenApp/Services/Feed/FeedService+Snapshots.swift")
        func function(_ name: String) throws -> Substring {
            let start = try XCTUnwrap(snaps.range(of: "func \(name)("), "missing \(name)")
            let end = try XCTUnwrap(snaps.range(of: "\n    }\n", range: start.upperBound..<snaps.endIndex))
            return snaps[start.lowerBound..<end.lowerBound]
        }
        let clear = try function("clearNoteLookupState")
        for line in ["resetFeedThreadReplies()", "unavailableNoteIds.removeAll()", "popularNoteScores.removeAll()",
                     "fetchingNoteIds.removeAll()", "fetchingNoteTimestamps.removeAll()", "noteFetchQueue.removeAll()",
                     "noteFetchTimer?.invalidate()", "noteFetchTimer = nil", "noteFetchPasses.removeAll()"] {
            XCTAssertTrue(clear.contains(line), "clearNoteLookupState: \(line)")
        }
        for name in ["restoreSnapshot", "applyDiskSnapshot", "clearInMemoryFeedState"] {
            let fn = try function(name)
            let call = try XCTUnwrap(fn.range(of: "\n        clearNoteLookupState()"), name)
            // Before the rows are rebuilt from what is left.
            let rebuild = try XCTUnwrap(fn.range(of: "recomputeFilteredNotes()"), name)
            XCTAssertLessThan(call.lowerBound, rebuild.lowerBound, name)
        }
    }

    /// #3: the mute list is applied on main, before it reads the config.
    func testMuteListRunsOnMain() throws {
        let mute = try src("HavenApp/Services/Nostr/NostrService+MuteList.swift")
        let fn = try body(of: "func applyOwnMuteList", in: mute, length: 1200)
        let guardMain = try XCTUnwrap(fn.range(of: "guard Thread.isMainThread else"))
        let hop = try XCTUnwrap(fn.range(of: "DispatchQueue.main.async { self.applyOwnMuteList(event, signedHere: signedHere) }"))
        let read = try XCTUnwrap(fn.range(of: "ConfigService.shared.allAccountNpubs"))
        XCTAssertLessThan(guardMain.lowerBound, hop.lowerBound)
        XCTAssertLessThan(hop.lowerBound, read.lowerBound)
    }

    /// #4: the wind-down task outlives its scene delegate and is ended when
    /// a discarded scene's relay stop finishes.
    func testWindDownTaskEndsWithoutTheDelegate() throws {
        let scene = try src("HavenApp-iOS/SceneDelegate.swift")
        let begin = try body(of: "beginBackgroundTask(withName: \"relay-wind-down\")", in: scene, length: 250)
        XCTAssertTrue(begin.contains("windDown.end()"))
        XCTAssertFalse(begin.contains("[weak self]"), "the expiry handler must not depend on the delegate")
        let disconnect = try body(of: "func sceneDidDisconnect", in: scene, length: 1400)
        XCTAssertTrue(disconnect.contains("stopRelay {"))
        XCTAssertTrue(disconnect.contains("windDown.end()"))
    }

    /// #5: background wakes complete once and the refresh wake keeps to its
    /// budget instead of a flat 25 s on top of the relay boot wait.
    func testBackgroundWakesCompleteOnce() throws {
        let app = try src("HavenApp-iOS/AppDelegate.swift")
        let refresh = try body(of: "static func handleAppRefreshTask", in: app, length: 2200)
        XCTAssertFalse(refresh.contains("task.setTaskCompleted"))
        XCTAssertFalse(refresh.contains("25_000_000_000"))
        XCTAssertTrue(refresh.contains("appRefreshBudgetSeconds - Date().timeIntervalSince(started)"))
        let processing = try body(of: "private static func handleBackgroundProcessingTask", in: app, length: 900)
        XCTAssertFalse(processing.contains("task.setTaskCompleted"))
        let once = try body(of: "final class BackgroundWakeCompletion", in: app, length: 1400)
        XCTAssertTrue(once.contains("guard !done else"))
        XCTAssertTrue(once.contains("work?.cancel()"))
    }

    /// #6: a link listed twice in the old not-found list no longer traps at
    /// every launch.
    func testLegacyNotFoundMigrationAllowsDuplicates() throws {
        let cache = try src("HavenApp/Services/MediaCacheService.swift")
        XCTAssertFalse(cache.contains("Dictionary(uniqueKeysWithValues: legacy"))
        let legacy = ["https://a/x.jpg", "https://a/x.jpg"]
        let now = Date()
        let migrated = Dictionary(legacy.map { ($0, now) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(migrated.count, 1)
    }
}
