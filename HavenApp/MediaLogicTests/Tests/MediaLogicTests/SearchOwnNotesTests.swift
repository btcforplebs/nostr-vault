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

    private struct Dated { let id: String; let pubkey: String; let at: Date }

    /// Search audit 1: 250 matching posts of your own filled the 200 places,
    /// were dropped after the cut, and the page said "No results found".
    func testYourOwnPostsNeverTakePlacesFromOthers() {
        let mine = (0..<250).map { Dated(id: "m\($0)", pubkey: $0 % 2 == 0 ? "aa" : "BB", at: Date(timeIntervalSince1970: 9_000 + Double($0))) }
        let theirs = (0..<96).map { Dated(id: "t\($0)", pubkey: "p\($0)", at: Date(timeIntervalSince1970: Double($0))) }
        let out = SearchOwnNotes.ranked(mine + theirs, accounts: ["aa", "bb"], follows: ["p3"], wot: [],
                                        limit: 200, pubkey: \.pubkey, createdAt: \.at, id: \.id)
        XCTAssertEqual(out.count, 96)
        XCTAssertEqual(out.prefix(3).map(\.id), ["t3", "t95", "t94"])
        XCTAssertEqual(SearchOwnNotes.ranked(theirs, accounts: [], follows: [], wot: [], limit: 10,
                                             pubkey: \.pubkey, createdAt: \.at, id: \.id).count, 10)
    }

    func testCountsTheAccountInUseForTheVaultHint() {
        let notes = [Note(id: "1", pubkey: "AA"), Note(id: "2", pubkey: "bb"), Note(id: "3", pubkey: "aa")]
        XCTAssertEqual(SearchOwnNotes.ids(notes, by: ["AA"], pubkey: \.pubkey, id: \.id), ["1", "3"])
        XCTAssertEqual(SearchOwnNotes.ids(notes, by: [], pubkey: \.pubkey, id: \.id), [])
    }

    func testNoAccountsKeepsEverything() {
        let notes = [Note(id: "1", pubkey: "aa"), Note(id: "2", pubkey: "bb")]
        XCTAssertEqual(SearchOwnNotes.drop(notes, accounts: [], pubkey: \.pubkey).map(\.id), ["1", "2"])
    }
}
