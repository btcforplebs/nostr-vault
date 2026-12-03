import XCTest
@testable import MediaLogic

/// WoT search drops notes written by any account on the device (they live
/// in Vault search) and keeps everyone else's, in order.
final class SearchOwnNotesTests: XCTestCase {
    private struct Note { let id: String; let pubkey: String }

    func testDropsNotesByEveryAccountOnTheDevice() {
        let notes = [
            Note(id: "1", pubkey: "aa"),      // active account
            Note(id: "2", pubkey: "friend"),
            Note(id: "3", pubkey: "bb"),      // another account on the device
            Note(id: "4", pubkey: "stranger"),
        ]
        let out = SearchOwnNotes.drop(notes, accounts: ["aa", "bb"], pubkey: \.pubkey)
        XCTAssertEqual(out.map(\.id), ["2", "4"])
    }

    func testMatchesKeysWhateverTheirCase() {
        let notes = [Note(id: "1", pubkey: "AbCd"), Note(id: "2", pubkey: "ef01")]
        XCTAssertEqual(SearchOwnNotes.drop(notes, accounts: ["abcd"], pubkey: \.pubkey).map(\.id), ["2"])
        XCTAssertEqual(SearchOwnNotes.drop(notes, accounts: ["ABCD"], pubkey: \.pubkey).map(\.id), ["2"])
    }

    func testNoAccountsKeepsEverything() {
        let notes = [Note(id: "1", pubkey: "aa"), Note(id: "2", pubkey: "bb")]
        XCTAssertEqual(SearchOwnNotes.drop(notes, accounts: [], pubkey: \.pubkey).map(\.id), ["1", "2"])
    }
}
