import XCTest
@testable import MediaLogic

/// Playing, streaming sats, split zaps and the publish forms beside them.
final class ListeningPagesTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testRepeatIsForSongsOnly() throws {
        XCTAssertTrue(AudioPlaybackRules.repeats(.wavlake))
        XCTAssertTrue(AudioPlaybackRules.repeats(.nostrTrack(address: "36787:a:b")))
        XCTAssertTrue(AudioPlaybackRules.repeats(nil))
        XCTAssertFalse(AudioPlaybackRules.repeats(.episode(guid: "g")))
        XCTAssertFalse(AudioPlaybackRules.repeats(.web))
        XCTAssertTrue(try source("Services/MusicPlayerService.swift").contains("AudioPlaybackRules.repeats(current?.source)"))
        XCTAssertTrue(try source("Services/MusicPlayerService+Interruptions.swift")
            .contains("repeatMode == .one, current?.isLive != true, AudioPlaybackRules.repeats(current?.source)"))
    }

    func testAnyAmountCanBeSplit() {
        let people = [SongZapSplit.Recipient(pubkey: "a", weight: SongZapSplit.maxWeight),
                      SongZapSplit.Recipient(pubkey: "b", weight: SongZapSplit.maxWeight - 1),
                      SongZapSplit.Recipient(pubkey: "c", weight: 1)]
        for total in [9_999_999_999_999, 1_234_567_890_123_456_789, Int.max] {
            XCTAssertEqual(SongZapSplit.shares(people, total: total).reduce(0) { $0 + $1.sats }, total)
        }
        XCTAssertEqual(SongZapSplit.shares(people, total: 100).map(\.sats), [50, 50, 0])
    }

    func testAProfileThatLoadsLateIsPaidFromThenOn() throws {
        let host = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
        let show = String(repeating: "f", count: 64)
        let now = ValueRecipients.forNostrShow(show: show, verifiedHosts: [host, second], lud16: [host: "a@x.y"])
        let later = ValueRecipients.forNostrShow(show: show, verifiedHosts: [host, second],
                                                 lud16: [host: "a@x.y", second: "b@x.y"])
        XCTAssertEqual(ValueRecipients.updated([], fresh: now), now)
        XCTAssertEqual(ValueRecipients.updated(now, fresh: later), later)
        XCTAssertEqual(ValueRecipients.updated(later, fresh: []), later, "a profile that dropped out changes nothing")
        let service = try source("Services/Audio/ValueStreamService.swift")
        XCTAssertTrue(service.contains("ValueRecipients.updated(p.recipients, fresh: Self.recipients(for: track).1)"))
        XCTAssertTrue(service.contains("nostr.fetchMissingProfiles(for: missing)"))
    }

    func testAZapStillOnItsWayIsNotMarkedFailed() throws {
        let sheet = try source("Views/Audio/SongSplitZapSheet.swift")
        XCTAssertTrue(sheet.contains("if case ZapService.ZapError.pending = error"))
        XCTAssertTrue(sheet.contains("= pending ? .sent : .failed"))
    }

    func testPublishingAnEpisodeClearsAnEarlierError() throws {
        let form = try source("Views/Podcasts/Publish/PodcastNewEpisodeView.swift")
        let publish = try XCTUnwrap(form.range(of: "private func publish()"))
        XCTAssertTrue(form[publish.lowerBound...].contains("error = nil"))
    }

    func testAHighlightStaysOpenUntilItIsSent() throws {
        let sheet = try source("Views/Articles/HighlightSheet.swift")
        XCTAssertTrue(sheet.contains("failure = await onPublish(passage, comment)"))
        XCTAssertTrue(sheet.contains("if failure == nil { dismiss() }"))
        let reader = try source("Views/Articles/ArticleReaderView.swift")
        XCTAssertFalse(reader.contains("try? await ModePostPublisher.publish"))
    }
}
