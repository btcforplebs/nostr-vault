import XCTest
@testable import MediaLogic

/// The remembered muted-word answers must be the matcher's own, and must
/// not outlive the word list they were made for.
final class MutedWordMemoTests: XCTestCase {
    private let texts = ["What an ASS!", "first class", "class ass", "", "Привет мир", "мирный",
                         "a spoiler\nalert here", "nothing to see"]

    func testAnswersAreTheMatchersAskedOnceOrTwice() {
        let memo = MutedWordMemo()
        let words = ["ass", "мир", "spoiler alert"]
        for _ in 0..<2 {
            for (i, text) in texts.enumerated() {
                XCTAssertEqual(memo.containsAny(text, words: words, id: "note\(i)"),
                               MutedWordMatch.containsAny(text, words: words), text)
                XCTAssertEqual(memo.containsAny(text, words: words, id: ""),
                               MutedWordMatch.containsAny(text, words: words), "no id: " + text)
            }
        }
    }

    func testANewWordListForgetsTheOldAnswers() {
        let memo = MutedWordMemo()
        XCTAssertTrue(memo.containsAny("free spam here", words: ["spam"], id: "a"))
        XCTAssertFalse(memo.containsAny("free spam here", words: ["eggs"], id: "a"), "the word was taken off the list")
        XCTAssertFalse(memo.containsAny("free spam here", words: [], id: "a"))
        XCTAssertTrue(memo.containsAny("free spam here", words: ["eggs", "spam"], id: "a"), "and put back")
    }

    /// A bare repost: first its own empty text, then its original's.
    func testOneIdAskedAboutAnotherTextIsMatchedAgain() {
        let memo = MutedWordMemo()
        XCTAssertFalse(memo.containsAny("", words: ["spam"], id: "repost"))
        XCTAssertFalse(memo.containsAny("a fine post", words: ["spam"], id: "repost"))
        XCTAssertTrue(memo.containsAny("free spam here", words: ["spam"], id: "repost"))
        XCTAssertFalse(memo.containsAny("a fine post", words: ["spam"], id: "repost"))
    }

    func testTwoMuteListsInTurnEachGiveTheirOwnAnswer() {
        let spam = MuteList(publicTags: [["word", "spam"]])
        let eggs = MuteList(publicTags: [["word", "eggs"]])
        for _ in 0..<2 {
            XCTAssertTrue(spam.hides(id: "a", content: "free spam here", tags: []))
            XCTAssertFalse(eggs.hides(id: "a", content: "free spam here", tags: []))
            XCTAssertTrue(eggs.hides(id: "b", content: "Eggs, again", tags: []))
            XCTAssertFalse(spam.hides(id: "b", content: "Eggs, again", tags: []))
        }
    }

    func testStartingOverWhenFullKeepsAnswersRight() {
        let memo = MutedWordMemo()
        for i in 0...MutedWordMemo.maxEntries {
            XCTAssertEqual(memo.containsAny("note \(i) spam", words: ["spam"], id: "n\(i)"), true)
        }
        XCTAssertTrue(memo.containsAny("note 0 spam", words: ["spam"], id: "n0"))
        XCTAssertFalse(memo.containsAny("note 0 ham", words: ["spam"], id: "n0"))
    }
}
