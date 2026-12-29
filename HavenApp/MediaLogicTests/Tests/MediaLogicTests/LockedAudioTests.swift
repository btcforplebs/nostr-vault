import AVFoundation
import XCTest
@testable import MediaLogic

/// An encrypted audio file in a message: opened on play, held in memory only,
/// and named nowhere with its key.
@MainActor
final class LockedAudioTests: XCTestCase {
    private static let key = String(repeating: "ab", count: 32)

    private func sealed(_ name: String = "a", mime: String = "audio/mpeg") -> DMFile.Sealed {
        DMFile.Sealed(url: URL(string: "https://files.example/\(name)")!, key: Self.key, nonce: String(repeating: "2", count: 24),
                      x: nil, ox: nil, mime: mime)
    }

    // MARK: - Words

    func testItIsARowAndItsKeyIsNowhere() {
        let link = DMFile.link(sealed())
        for text in [link, "hear (\(link))", "\t\(link).", "\(link) \(link)"] {
            let split = DMAttachment.split(text, withVideos: true)
            XCTAssertEqual(split.audio.map(\.absoluteString), [link], text)
            XCTAssertEqual(split.images + split.videos, [], "a photo or file tile loads by itself")
            XCTAssertFalse(split.text.contains("nv-dm"))
            XCTAssertEqual(DMAttachment.namingFiles(split).audio.count, 1, "a group draws its row too")
            for shown in [DMFile.displayText(text), MessagePreview.text(text), MessageLinks.split(split.text).text] {
                XCTAssertFalse(shown.contains("http"), shown)
                XCTAssertFalse(shown.contains(Self.key))
            }
        }
        XCTAssertEqual(DMFile.displayText(link), "Audio")
        XCTAssertEqual(MessagePreview.text(link), "Audio")
        XCTAssertEqual(MessagePreview.text(DMFile.link(sealed(mime: "application/pdf"))), "File")
        XCTAssertFalse(LockedAudio.id(sealed()).contains(Self.key))
        XCTAssertNotEqual(LockedAudio.id(sealed()), LockedAudio.id(sealed("b")))
    }

    func testPastTheTenthItIsNamed() {
        let links = (0..<12).map { DMFile.link(sealed("\($0)")) }
        let split = DMAttachment.split(links.joined(separator: " "))
        XCTAssertEqual(split.audio.count, 10)
        XCTAssertEqual(split.text, "Audio Audio")
    }

    // MARK: - Playing

    private var current: String?
    private var played: [String] = []
    private var toggles = 0
    private var opened: [String] = []
    private var waiting: [CheckedContinuation<Data, Error>] = []

    private func audio() -> LockedAudio {
        LockedAudio(player: .init(currentID: { [unowned self] in current },
                                  play: { [unowned self] in played.append($0); current = $0 },
                                  toggle: { [unowned self] in toggles += 1 }),
                    open: { [unowned self] sealed in
                        opened.append(sealed.url.lastPathComponent)
                        return try await withCheckedThrowingContinuation { self.waiting.append($0) }
                    })
    }

    private func settle(_ ready: @MainActor () -> Bool) async {
        for _ in 0..<500 where !ready() { try? await Task.sleep(for: .milliseconds(2)) }
        for _ in 0..<5 { await Task.yield() }
    }

    func testPlayOpensItOnceAndLetsGoWhenThePlayerMovesOn() async {
        let audio = audio(), file = sealed()
        XCTAssertEqual(opened, [], "nothing before the tap")
        audio.tap(file)
        XCTAssertEqual(audio.opening, .init(id: LockedAudio.id(file)))
        await settle { !self.waiting.isEmpty }
        waiting.removeFirst().resume(returning: Data([1, 2, 3]))
        await settle { !self.played.isEmpty }
        XCTAssertNil(audio.opening)
        XCTAssertEqual(played, [LockedAudio.id(file)])
        XCTAssertNotNil(audio.item(for: URL(string: LockedAudio.id(file))!))
        XCTAssertNil(audio.item(for: URL(string: LockedAudio.id(sealed("b")))!))
        XCTAssertNil(audio.item(for: URL(string: "https://a.example/a.mp3")!))
        audio.playerMoved()
        XCTAssertTrue(audio.isHolding, "still on it")
        audio.tap(file)
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(opened, ["a"])
        current = nil
        audio.playerMoved()
        XCTAssertFalse(audio.isHolding)
        XCTAssertNil(audio.item(for: URL(string: LockedAudio.id(file))!))
    }

    func testASecondTapStopsTheOpening() async {
        let audio = audio()
        audio.tap(sealed())
        await settle { !self.waiting.isEmpty }
        audio.tap(sealed())
        XCTAssertNil(audio.opening)
        waiting.removeFirst().resume(returning: Data([1]))
        await settle { false }
        XCTAssertEqual(played, [])
        XCTAssertFalse(audio.isHolding)
    }

    func testALaterStartElsewhereWins() async {
        let audio = audio()
        audio.tap(sealed())
        await settle { !self.waiting.isEmpty }
        current = "a song"
        waiting.removeFirst().resume(returning: Data([1]))
        await settle { audio.opening == nil }
        XCTAssertEqual(played, [])
        XCTAssertFalse(audio.isHolding)
    }

    func testAFailureSaysSoAndCanBeTriedAgain() async {
        let audio = audio(), file = sealed()
        audio.tap(file)
        await settle { !self.waiting.isEmpty }
        waiting.removeFirst().resume(throwing: DMFile.Refusal.ox)
        await settle { audio.opening?.failed == true }
        XCTAssertEqual(audio.opening, .init(id: LockedAudio.id(file), failed: true))
        audio.tap(file)
        XCTAssertEqual(audio.opening, .init(id: LockedAudio.id(file)))
        await settle { !self.waiting.isEmpty }
        waiting.removeFirst().resume(returning: Data())
        await settle { audio.opening?.failed == true }
        XCTAssertEqual(audio.opening?.failed, true, "an empty file is no sound")
        XCTAssertEqual(played, [])
    }

    /// AVFoundation reads a real sound from the bytes in memory, start to end.
    func testTheSystemPlayerReadsItFromMemory() async throws {
        let rate = 8_000, count = rate * 2
        func le(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(value >> (8 * $0) & 255) }) }
        var wav = Data("RIFF".utf8) + le(36 + count * 2, 4) + Data("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2)
        wav += le(rate, 4) + le(rate * 2, 4) + le(2, 2) + le(16, 2) + Data("data".utf8) + le(count * 2, 4)
        for i in 0..<count { wav += le(Int(8_000 * sin(Double(i) / 5)) & 0xFFFF, 2) }
        for mime in ["audio/wav", "audio/x-wav"] {
            let sound = SoundInMemory(wav, mime: mime)
            let asset = sound.asset(at: URL(string: LockedAudio.id(sealed()))!)
            let seconds = try await asset.load(.duration).seconds
            XCTAssertEqual(seconds, 2, accuracy: 0.05, mime)
            let playable = try await asset.load(.isPlayable)
            XCTAssertTrue(playable, mime)
            _ = sound
        }
    }

    // MARK: - Source

    func testNothingUnlockedIsWritten() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp")
        func source(_ path: String) throws -> String { try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8) }
        for path in ["Services/Audio/LockedAudio.swift", "Services/Audio/LockedAudio+App.swift", "Views/DM/LockedAudioRow.swift"] {
            for writes in ["write(", "FileManager", "keep(", "UserDefaults", "onAppear", ".task", "print(", "addLog", "Logger"] {
                XCTAssertFalse(try source(path).contains(writes), path + " " + writes)
            }
        }
        let transfer = try source("Services/DM/DMFileTransfer.swift")
        for name in ["static func openInMemory", "static func fetchPlain"] {
            let start = try XCTUnwrap(transfer.range(of: name)).upperBound
            let body = transfer[start...].components(separatedBy: "\n    }\n")[0]
            XCTAssertFalse(body.contains("keep("), name)
            XCTAssertFalse(body.contains("write("), name)
        }
        XCTAssertTrue(transfer.contains("removeItem(at: old)"))
        XCTAssertTrue(try source("Views/Groups/GroupBubble.swift").contains("LockedAudioRows("))
        XCTAssertTrue(try source("Views/DM/MessageBubbleView.swift").contains("LockedAudioRows("))
    }
}
