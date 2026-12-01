import XCTest
@testable import MediaLogic

/// "Podcasters to follow" ranking: the 8 shared cases in
/// RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §6, which web
/// `podcast-people.test.js` and the Android twin pin too.
final class PodcastPeopleRankingTests: XCTestCase {
    private func k(_ n: Int) -> String { String(format: "%064x", n) }
    private typealias Show = PodcastPeopleRanking.Show

    private func rank(_ shows: [Show], me: String = "", follows: Set<String> = [], blocked: Set<String> = [],
                      cap: Int = PodcastPeopleRanking.defaultCap) -> [PodcastPerson] {
        PodcastPeopleRanking.rank(shows, me: me, follows: follows, blocked: blocked, cap: cap)
    }

    // 1
    func testUpperAndLowerCaseAreOnePerson() {
        let a = String(repeating: "ab", count: 32)
        let out = rank([Show(sharers: [a.uppercased()], signer: nil), Show(sharers: [a], signer: nil),
                        Show(sharers: [k(9)], signer: nil)])
        XCTAssertEqual(out, [PodcastPerson(pubkey: a, shows: 2), PodcastPerson(pubkey: k(9), shows: 1)])
    }

    // 2
    func testSharerSignerAndHostOfOneShowCountsOnce() {
        let out = rank([Show(sharers: [k(1)], signer: k(1), hosts: [k(1), k(2)])])
        XCTAssertEqual(out, [PodcastPerson(pubkey: k(1), shows: 1), PodcastPerson(pubkey: k(2), shows: 1)])
    }

    // 3
    func testDropsMeFollowsAndBlocked() {
        let out = rank([Show(sharers: [k(1), k(2), k(3), k(4), k(5)], signer: nil)],
                       me: k(1), follows: [k(2)], blocked: [k(3).uppercased()])
        XCTAssertEqual(out.map(\.pubkey), [k(4), k(5)])
    }

    // 4
    func testMostShowsFirst() {
        let out = rank([Show(sharers: [k(1), k(2), k(3)], signer: nil),
                        Show(sharers: [k(1), k(3)], signer: nil),
                        Show(sharers: [k(1)], signer: nil)])
        XCTAssertEqual(out.map(\.pubkey), [k(1), k(3), k(2)])
        XCTAssertEqual(out.map(\.shows), [3, 2, 1])
    }

    // 5
    func testTiesKeepFirstSeenOrderShowsThenSharersSignerHosts() {
        let out = rank([Show(sharers: [k(5)], signer: k(4), hosts: [k(3)]),
                        Show(sharers: [k(2)], signer: k(1), hosts: [])])
        XCTAssertEqual(out.map(\.pubkey), [k(5), k(4), k(3), k(2), k(1)])
    }

    // 6
    func testFewerThanTwoPeopleHidesTheShelf() {
        XCTAssertEqual(rank([]), [])
        XCTAssertEqual(rank([Show(sharers: [k(1), k(2)], signer: nil)], follows: [k(2)]), [])
    }

    // 7
    func testCap() {
        let shows = [Show(sharers: (1...25).map(k), signer: nil)]
        XCTAssertEqual(rank(shows).map(\.pubkey), (1...20).map(k), "default cap 20")
        XCTAssertEqual(rank(shows, cap: 3).count, 3)
    }

    // 8
    func testDropsKeysThatAreNot64Hex() {
        let npub = "npub1" + String(repeating: "q", count: 58)
        let out = rank([Show(sharers: ["", npub, "abc", String(repeating: "z", count: 64), k(1), k(2)], signer: "")])
        XCTAssertEqual(out.map(\.pubkey), [k(1), k(2)])
    }

    func testDiscoveryRowsMapToShows() {
        var s = DiscoveredNostrShow(pubkey: k(7), title: "S")
        s.hosts = [k(8)]
        s.people.add(k(9), ring: .circle, at: 1)
        var f = DiscoveredPodcastFeed(url: "https://f")
        f.people.add(k(6), ring: .web, at: 1)
        XCTAssertEqual(PodcastPeopleRanking.shows([.show(s), .feed(f)]),
                       [Show(sharers: [k(9)], signer: k(7), hosts: [k(8)]), Show(sharers: [k(6)], signer: nil)])
    }
}
