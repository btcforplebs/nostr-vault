import XCTest
@testable import MediaLogic

final class SongShareTests: XCTestCase {
    private let pk = "75462f4dece4fbde54a535cfa09eb0d329bda090a9c2f9ed6b5f9d1d2fb6c15b"

    func testNaddrRoundTripsToTheSongAddressWithPublicHintsOnly() throws {
        let address = "36787:\(pk):01048995-9644-410a-904b-8c16aecf190b"
        let naddr = try XCTUnwrap(SongShare.naddr(address: address, relays: [
            "ws://localhost:3355", "wss://relay.primal.net", "wss://relay.primal.net/",
            "wss://relay.btcforplebs.com", "wss://a.example.com", "wss://b.example.com"]))
        XCTAssertTrue(naddr.hasPrefix("naddr1"))
        guard case .address(let coordinate)? = QuoteReference.target(ofBech32: naddr),
              let parts = QuoteReference.parseCoordinate(coordinate) else { return XCTFail("not an address") }
        XCTAssertEqual(parts.kind, 36787)
        XCTAssertEqual(parts.pubkey, pk)
        XCTAssertEqual(parts.dTag, "01048995-9644-410a-904b-8c16aecf190b")
        let fewer = try XCTUnwrap(SongShare.naddr(address: address, relays: ["wss://relay.primal.net"]))
        XCTAssertLessThan(fewer.count, naddr.count, "hints are written")
        XCTAssertEqual(SongShare.naddr(address: address, relays: ["ws://localhost:3355"]),
                       SongShare.naddr(address: address, relays: []), "this device's relay is never a hint")
    }

    func testNaddrRefusesNonSongs() {
        XCTAssertNil(SongShare.naddr(address: "30023:\(pk):x", relays: []))
        XCTAssertNil(SongShare.naddr(address: "36787:\(pk):", relays: []))
        XCTAssertNil(SongShare.naddr(address: "garbage", relays: []))
    }

    func testNoteTextNamesTheSongThenItsCard() {
        XCTAssertEqual(SongShare.noteText(title: "untitled", artist: " 猫 シ Corp.", naddr: "naddr1abc"),
                       "untitled by 猫 シ Corp.\n\nnostr:naddr1abc")
        XCTAssertEqual(SongShare.noteText(title: "Song", artist: "  ", naddr: nil), "Song")
        XCTAssertEqual(SongShare.link(naddr: "naddr1abc")?.absoluteString, "https://nostrvault.app/thread/naddr1abc")
    }

    func testQuoteTagsForEmbeddedSongsOnly() throws {
        let song = try XCTUnwrap(SongShare.naddr(address: "36787:\(pk):d1", relays: []))
        let other = try XCTUnwrap(NostrWebLink.naddr(kind: 30023, pubkey: pk, identifier: "post"))
        let text = "Listen nostr:\(song) and again nostr:\(song) plus nostr:\(other)"
        XCTAssertEqual(SongShare.quoteTags(in: text, relayHint: "wss://r.example.com"),
                       [["q", "36787:\(pk):d1", "wss://r.example.com"]])
        XCTAssertEqual(SongShare.quoteTags(in: "no songs here"), [])
    }
}
