import SwiftUI
import XCTest
@testable import MediaLogic

/// "Waking your signer…" fades in and out, and what is below it moves with it.
/// The views pull in the whole app, so the wiring is read from their source.
final class SignerWakingNoteTests: XCTestCase {
    /// Each screen with the note, how many notes it has (Connect Signer has
    /// one for the Mac and one for iPhone), and when it shows them.
    private let screens = [
        ("Settings/AddAccountSheetView", 1, "isWorking || isPairing"),
        ("Settings/ConnectSignerSheetView", 2, "isConnecting"),
        ("SetupWizard/IdentityStepView", 1, "isConnectingBunker"),
        ("SetupWizard/UseNostrKeyStep", 1, "isWorking"),
    ]

    private func count(_ piece: String, in text: String) -> Int { text.components(separatedBy: piece).count - 1 }

    func testEveryScreenMakesRoomForItsNote() throws {
        for (path, notes, waiting) in screens {
            let source = try MotionBarsSource.read("HavenApp/Views/\(path).swift")
            XCTAssertEqual(count(" SignerWakingNote(", in: source), notes, path)
            XCTAssertEqual(count(".movesWithSignerWakingNote(waiting: \(waiting))", in: source), notes, path)
            XCTAssertTrue(source.contains("if \(waiting) {"), path)
        }
    }

    func testTheNoteUsesTheNamedMove() throws {
        let note = try MotionBarsSource.read("HavenApp/Views/Components/SignerWakingNote.swift")
        XCTAssertTrue(note.contains(".transition(Motion.line)"))
        XCTAssertTrue(note.contains("content.makesRoom(for: waiting && nip46.wakingSigner)"))
        let engine = try MotionBarsSource.read("HavenApp/Services/Motion.swift")
        XCTAssertTrue(engine.contains("animation(Motion.moving(Motion.tapOpen), value: showsLine)"))
    }

    /// Nothing travels, and the note never fades out under what took its place.
    func testReduceMotionOnlyFadesItIn() {
        XCTAssertNil(Motion.moving(Motion.tapOpen, reduced: true))
        let reduced = String(describing: Motion.line(reduced: true))
        XCTAssertNotEqual(reduced, String(describing: Motion.line(reduced: false)))
    }
}
