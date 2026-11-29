import XCTest
@testable import MediaLogic

final class LiveChatTests: XCTestCase {
    private let host = String(repeating: "a1", count: 32)
    private let service = String(repeating: "b2", count: 32)
    private let payer = String(repeating: "c3", count: 32)

    private var stream: String { LiveChat.address(authorPubkey: host, identifier: "show") }

    private func zapRequestJSON(pubkey: String, content: String, amountMsat: String?,
                                address: String? = nil) -> String {
        var tags: [[String]] = [["p", host], ["a", address ?? stream]]
        if let amountMsat { tags.append(["amount", amountMsat]) }
        let object: [String: Any] = ["pubkey": pubkey, "content": content, "tags": tags]
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    // MARK: - Addressing

    func testAddressIsTheStreamCoordinate() {
        XCTAssertEqual(LiveChat.address(authorPubkey: host, identifier: "abc"), "30311:\(host):abc")
    }

    /// zap.stream publishes a stream on the host's behalf. Paying the author
    /// would pay zap.stream.
    func testHostComesFromTheHostRoleTagWhenTheStreamWasPublishedByAService() {
        let tags = [["p", payer, "", "Speaker"], ["p", host, "wss://relay.zap.stream", "Host"]]
        XCTAssertEqual(LiveChat.hostPubkey(authorPubkey: service, tags: tags), host)
    }

    func testHostFallsBackToTheAuthorWhenNobodyIsTaggedHost() {
        XCTAssertEqual(LiveChat.hostPubkey(authorPubkey: host, tags: [["p", payer, "", "Speaker"]]), host)
        XCTAssertEqual(LiveChat.hostPubkey(authorPubkey: host, tags: []), host)
    }

    // MARK: - Following

    /// shosho.live signs every stream with its own key (85df822a…) and names
    /// the streamer only as `Host`. Tags are from a real one, 2026-09-26.
    func testAFollowedHostsServicePublishedStreamIsFollowed() {
        let tags = [
            ["d", "4dbfc337-fbc2-4cb3-b454-93a6e1cefde0"],
            ["status", "live"],
            ["p", host, "", "host"],
            ["service", "https://api.shosho.live/api/v1"],
        ]
        XCTAssertTrue(LiveChat.isFollowed(authorPubkey: service, tags: tags, follows: [host]))
        XCTAssertFalse(LiveChat.isFollowed(authorPubkey: service, tags: tags, follows: [payer]))
    }

    func testAStreamTheOwnerFollowsTheAuthorOfIsFollowed() {
        XCTAssertTrue(LiveChat.isFollowed(authorPubkey: host, tags: [], follows: [host]))
    }

    /// A `#p` query also returns streams a followed pubkey only guests on.
    func testAFollowedGuestDoesNotMakeTheStreamFollowed() {
        let tags = [["p", payer, "", "Speaker"], ["p", host, "", "Host"]]
        XCTAssertFalse(LiveChat.isFollowed(authorPubkey: service, tags: tags, follows: [payer]))
    }

    // MARK: - On air

    private let t0: Int64 = 1_790_000_000

    func testALiveEventUpdatedWithinTheHourIsOnAir() {
        XCTAssertTrue(LiveChat.isOnAir(status: "live", createdAt: t0, ends: nil, now: t0 + 3600))
        XCTAssertTrue(LiveChat.isOnAir(status: nil, createdAt: t0, ends: nil, now: t0 + 60))
    }

    /// Seen 2026-09-26: `live` events 6h to 111h old, every URL a 404.
    func testALiveEventNobodyHasUpdatedForAnHourIsOffAir() {
        XCTAssertFalse(LiveChat.isOnAir(status: "live", createdAt: t0, ends: nil, now: t0 + 3601))
    }

    func testAStreamPastItsEndsTimeOrEndedIsOffAir() {
        XCTAssertFalse(LiveChat.isOnAir(status: "live", createdAt: t0, ends: t0 + 10, now: t0 + 10))
        XCTAssertFalse(LiveChat.isOnAir(status: "ended", createdAt: t0, ends: nil, now: t0))
    }

    func testOnlyAnHLSPlaylistIsAPlayableStreamURL() {
        let playable = [
            "https://customer-51tzzrmdygiq19h7.cloudflarestream.com/b919559ef7b1b5512b83d273bf8cb363/manifest/video.m3u8",
            "https://api.streamroad.money/x/hls/live.m3u8?token=abc",
        ]
        for raw in playable { XCTAssertTrue(LiveChat.isPlayableStreamURL(URL(string: raw)!), raw) }
        // A youtube.com/live page was in a real `streaming` tag.
        let unplayable = ["https://youtube.com/live/YbnlF1CRqok", "rtmp://e/live.m3u8", "https://e/watch?v=x.m3u8"]
        for raw in unplayable { XCTAssertFalse(LiveChat.isPlayableStreamURL(URL(string: raw)!), raw) }
    }

    /// zap.stream's events carry HLS and `moq://` side by side (measured
    /// 2026-10-04, HLS first). Order is not part of the format, so the HLS one
    /// must win from either position.
    func testPlayableStreamURLSkipsAnUnplayableFirstStreamingTag() {
        let hls = "https://api-uk.zap.stream/537a/hls/live.m3u8"
        let moqFirst = [["d", "x"], ["streaming", "moq://api-uk.zap.stream:1443/"], ["streaming", hls]]
        XCTAssertEqual(LiveChat.playableStreamURL(tags: moqFirst)?.absoluteString, hls)
        let hlsFirst = [["streaming", hls], ["streaming", "moq://api-uk.zap.stream:1443/"]]
        XCTAssertEqual(LiveChat.playableStreamURL(tags: hlsFirst)?.absoluteString, hls)
        XCTAssertNil(LiveChat.playableStreamURL(tags: [["streaming", "moq://e:1443/"], ["streaming", "rtmp://e/live.m3u8"]]))
        XCTAssertNil(LiveChat.playableStreamURL(tags: [["streaming"]]))
    }

    /// The live frame (`thumb`) leads, the cover (`image`) is the fallback.
    func testPreviewImagesPutTheLiveFrameBeforeTheCover() {
        let thumb = "https://api-uk.zap.stream/537a/thumb.webp?n=1791135949"
        let cover = "https://blossom.nogood.studio/6d5b"
        let both = [["image", cover], ["thumb", thumb]]
        XCTAssertEqual(LiveChat.previewImageURLs(tags: both).map(\.absoluteString), [thumb, cover])
        XCTAssertEqual(LiveChat.previewImageURLs(tags: [["image", cover]]).map(\.absoluteString), [cover])
        XCTAssertEqual(LiveChat.previewImageURLs(tags: [["thumb", cover], ["image", cover]]).count, 1, "no duplicate")
        XCTAssertEqual(LiveChat.previewImageURLs(tags: [["image", " "], ["thumb", "data:image/png;base64,AA"]]), [])
    }

    // MARK: - Where the chat is

    /// zap.stream is the documented relay and, measured across every live
    /// stream on 2026-09-07, carries none of the chat. It stays in the list
    /// because it is the address other clients look for, but it is asked last.
    func testChatRelaysPreferTheStreamsOwnAnswerAndNeverLeadWithZapStream() {
        let ordered = LiveChat.chatRelays(streamRelays: ["wss://streamer.example"],
                                          userRelays: ["wss://my.relay"])
        XCTAssertEqual(ordered.first, "wss://streamer.example")
        XCTAssertEqual(Array(ordered.dropFirst(1).prefix(LiveChat.defaultChatRelays.count)), LiveChat.defaultChatRelays)
        XCTAssertEqual(ordered.dropLast().last, "wss://my.relay")
        // Five sockets is the budget, and zap.stream is the first thing cut:
        // it is asked only when nothing better filled the list (two
        // defaults since damus left, 2026-11-29, so here it comes last).
        XCTAssertEqual(ordered.last, LiveChat.streamRelay)
        XCTAssertFalse(LiveChat.chatRelays(streamRelays: ["wss://s.example"], userRelays: ["wss://u1.example", "wss://u2.example"])
            .contains(LiveChat.streamRelay))
        XCTAssertEqual(LiveChat.chatRelays(streamRelays: [], userRelays: []).last, LiveChat.streamRelay)
    }

    /// Hosts advertise both forms. Two sockets to one relay prints every
    /// message twice.
    func testTrailingSlashAndCaseDoNotOpenTheSameRelayTwice() {
        let ordered = LiveChat.chatRelays(streamRelays: ["wss://relay.snort.social/", "WSS://RELAY.SNORT.SOCIAL"],
                                          userRelays: [], limit: 10)
        XCTAssertEqual(ordered.filter { $0.lowercased().contains("relay.snort.social") }.count, 1)
        XCTAssertEqual(ordered.first, "wss://relay.snort.social")
    }

    func testChatRelaysDropUnusableEntriesAndRespectTheLimit() {
        let ordered = LiveChat.chatRelays(streamRelays: ["", "https://example.com", "not a url"],
                                          userRelays: ["wss://a.relay", "wss://b.relay"], limit: 3)
        XCTAssertEqual(ordered.count, 3)
        XCTAssertEqual(ordered, LiveChat.defaultChatRelays + ["wss://a.relay"])
        XCTAssertNil(LiveChat.normalizedRelay("https://example.com"))
        XCTAssertEqual(LiveChat.normalizedRelay(" wss://relay.example.com/ "), "wss://relay.example.com")
    }

    // MARK: - Chat messages

    func testChatMessageKeepsItsAuthorAndText() {
        let message = LiveChat.message(id: "1", pubkey: payer, kind: 1311, createdAt: 100,
                                       content: "  gm  ", tags: [["a", "30311:x:y"]])
        XCTAssertEqual(message?.authorPubkey, payer)
        XCTAssertEqual(message?.text, "gm")
        XCTAssertFalse(message?.isZap ?? true)
    }

    func testEmptyAndUnknownKindsAreDropped() {
        XCTAssertNil(LiveChat.message(id: "1", pubkey: payer, kind: 1311, createdAt: 1, content: "   ", tags: []))
        XCTAssertNil(LiveChat.message(id: "1", pubkey: payer, kind: 1, createdAt: 1, content: "hi", tags: []))
        XCTAssertNil(LiveChat.message(id: "", pubkey: payer, kind: 1311, createdAt: 1, content: "hi", tags: []))
    }

    // MARK: - Zap receipts

    /// The receipt is signed by the LNURL provider, so attributing the row to
    /// its pubkey credits the payment processor instead of the person.
    func testZapIsAttributedToThePayerFromTheEmbeddedRequest() {
        let tags = [["description", zapRequestJSON(pubkey: payer, content: "nice stream", amountMsat: "21000")]]
        let message = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5,
                                       content: "", tags: tags, streamAddress: stream,
                                       verifyRequest: { _ in true })
        XCTAssertEqual(message?.authorPubkey, payer)
        XCTAssertEqual(message?.zapSats, 21)
        XCTAssertEqual(message?.text, "nice stream")
    }

    /// Whoever signs the receipt writes the request inside it. Unless the
    /// payer signed that request, it can name anyone, and the row's Mute
    /// would mute them (Tron, PR 1306).
    func testZapWithAnUnsignedRequestNamesNobody() {
        let request = zapRequestJSON(pubkey: payer, content: "https://a.example/x.gif", amountMsat: "21000")
        var checked: String?
        let message = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5, content: "",
                                       tags: [["description", request], ["P", payer]], streamAddress: stream,
                                       verifyRequest: { checked = $0; return false })
        XCTAssertEqual(checked, request)
        XCTAssertNil(message?.authorPubkey)
        XCTAssertEqual(message?.zapSats, 21)
        XCTAssertEqual(message?.text, "https://a.example/x.gif")
    }

    /// Every zap request is public. A real one made for some other note or
    /// stream, wrapped in a fresh receipt tagged with this stream, must not
    /// put its payer's name and old comment here (Tron, PR 1306).
    func testZapWithASignedRequestForAnotherAddressNamesNobody() {
        let other = LiveChat.address(authorPubkey: host, identifier: "other-show")
        let request = zapRequestJSON(pubkey: payer, content: "old comment", amountMsat: "21000", address: other)
        let message = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5, content: "",
                                       tags: [["description", request], ["a", stream]], streamAddress: stream,
                                       verifyRequest: { _ in true })
        XCTAssertNil(message?.authorPubkey)

        let noAddress = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5, content: "",
                                         tags: [["description", zapRequestJSON(pubkey: payer, content: "", amountMsat: nil)]],
                                         verifyRequest: { _ in true })
        XCTAssertNil(noAddress?.authorPubkey)
    }

    /// Neither the receipt's `P` tag nor its signer is the payer's word.
    func testZapWithoutADescriptionNamesNobody() {
        let withP = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5, content: "",
                                     tags: [["P", payer], ["amount", "5000"]], verifyRequest: { _ in true })
        XCTAssertNil(withP?.authorPubkey)
        XCTAssertEqual(withP?.zapSats, 5)

        let bare = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5, content: "", tags: [])
        XCTAssertNil(bare?.authorPubkey)
        XCTAssertEqual(bare?.zapSats, 0)
    }

    /// Providers have been seen copying the request through a channel that
    /// leaves raw control bytes in the string; JSONSerialization refuses those.
    func testZapRequestWithControlCharactersStillParses() {
        let dirty = zapRequestJSON(pubkey: payer, content: "hi", amountMsat: "1000")
            .replacingOccurrences(of: "\"hi\"", with: "\"h\u{0007}i\"")
        let message = LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5,
                                       content: "", tags: [["description", dirty]], streamAddress: stream,
                                       verifyRequest: { _ in true })
        XCTAssertEqual(message?.authorPubkey, payer)
        XCTAssertEqual(message?.text, "hi")
    }

    // MARK: - Amounts

    /// The one that matters for live: zap.stream receipts routinely carry the
    /// invoice and nothing else, and a stream chat full of "⚡ 0" is useless.
    func testAmountFallsBackToTheInvoiceWhenNoTagCarriesIt() {
        let tags = [["bolt11", "lnbc2500u1pvjluezpp5abcdef"],
                    ["description", zapRequestJSON(pubkey: payer, content: "", amountMsat: nil)]]
        XCTAssertEqual(LiveChat.message(id: "z", pubkey: service, kind: 9735, createdAt: 5,
                                        content: "", tags: tags)?.zapSats, 250_000)
    }

    /// Note detail and the Relay tab total receipts with no request in hand:
    /// an invoice-only receipt must count its sats, not 0.
    func testReceiptOnlyAmountReadsTheRequestThenTheInvoice() {
        let invoiceOnly = [["bolt11", "lnbc2500u1pvjluezpp5abcdef"],
                           ["description", zapRequestJSON(pubkey: payer, content: "", amountMsat: nil)]]
        XCTAssertEqual(LiveChat.zapAmountSats(receiptTags: invoiceOnly), 250_000)
        let tagged = [["bolt11", "lnbc2500u1pvjluezpp5abcdef"],
                      ["description", zapRequestJSON(pubkey: payer, content: "", amountMsat: "21000")]]
        XCTAssertEqual(LiveChat.zapAmountSats(receiptTags: tagged), 21)
    }

    func testBolt11Multipliers() {
        XCTAssertEqual(LiveChat.satsFromBolt11("lnbc2500u1pvjluez"), 250_000)
        XCTAssertEqual(LiveChat.satsFromBolt11("lnbc10n1pvjluez"), 1)
        XCTAssertEqual(LiveChat.satsFromBolt11("lnbc1m1pvjluez"), 100_000)
        XCTAssertEqual(LiveChat.satsFromBolt11("LNBC1P1PVJLUEZ"), nil)   // 1 pico-BTC rounds under a sat
        XCTAssertEqual(LiveChat.satsFromBolt11("lntb20m1pvjluez"), 2_000_000)
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc1pvjluez"))            // amountless invoice
        XCTAssertNil(LiveChat.satsFromBolt11("not-an-invoice"))
    }

    /// An amountless invoice ("pay me what you like") is legal and zap
    /// receipts do carry them. The digits after `lnbc` in one of those are not
    /// an amount — they are the bech32 separator and the start of the data
    /// part. Reading them as an amount invents a number, and because bech32's
    /// charset contains `m`/`u`/`n`/`p`, which number it invents depends on
    /// the random first character of the payload.
    func testAmountlessInvoicesReportNothingWhateverTheDataStartsWith() {
        // Data part starting with an ordinary bech32 character: this used to
        // read as 1 whole BTC.
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc1qqqqsyqcyq5rqwzqfqypqdq5"))
        // Data part starting with a multiplier letter: 1 micro-BTC, 100 sats.
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc1u3qqqsyqcyq5rqwzqfqypq"))
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc1n3qqqsyqcyq5rqwzqfqypq"))
        XCTAssertNil(LiveChat.satsFromBolt11("lntb1qqqqsyqcyq5rqwzqfqypqdq5"))
    }

    /// The digit run comes off the wire unbounded, and `*` traps on overflow
    /// in Swift — a hostile invoice must return nil, not kill the app.
    func testAbsurdAmountsDoNotTrap() {
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc99999999999999999m1pvjluez"))
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc999999999999999999999999991pvjluez"))
        // 21 million BTC is the whole supply; anything at or past it is junk.
        XCTAssertNil(LiveChat.satsFromBolt11("lnbc21000000001pvjluez"))
    }

    /// The bech32 separator is the *last* `1`, because the data charset has no
    /// `1` in it. Anchoring on the first one mis-splits any invoice whose
    /// amount contains a 1.
    func testAmountContainingAOneIsNotCutShort() {
        XCTAssertEqual(LiveChat.satsFromBolt11("lnbc1500n1pvjluez"), 150)
        XCTAssertEqual(LiveChat.satsFromBolt11("lnbc21u1pvjluez"), 2_100)
    }

    /// The request's own amount is the zapper's stated intent and wins over a
    /// receipt tag a relay may have added.
    func testRequestAmountBeatsReceiptAmount() {
        XCTAssertEqual(LiveChat.zapAmountSats(receiptTags: [["amount", "1000"]],
                                              requestTags: [["amount", "7000"]]), 7)
    }

    // MARK: - Live feed: Global

    func testGlobalGateOpensOnlyForAnAccountWithNoWebOfTrust() {
        XCTAssertEqual(LiveChat.globalGate(trust: nil, hasNoWebOfTrustYet: true), .everyone)
        XCTAssertEqual(LiveChat.globalGate(trust: [], hasNoWebOfTrustYet: true), .newAccount)
        // Graph not read yet: fail closed, an account with follows must not flash unfiltered.
        XCTAssertEqual(LiveChat.globalGate(trust: [], hasNoWebOfTrustYet: false), .trusted([]))
        XCTAssertEqual(LiveChat.globalGate(trust: ["a"], hasNoWebOfTrustYet: false), .trusted(["a"]))
    }

    /// The real adult stream on the default relays (2026-10-12) had no tag, only a 🔞 in the title.
    func testAdultStreamsAreRecognised() {
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["title", "The weekend grind... 🔞"], ["t", "gaming"]]))
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["title", "Late show"], ["content-warning", ""]]))
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["title", "Late show"], ["t", "NSFW"]]))
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["L", "content-warning"], ["l", "nudity", "content-warning"]]))
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["title", "chill stream (NSFW)"]]))
        XCTAssertTrue(LiveChat.isAdultStream(tags: [["summary", "#nsfw after midnight"]]))
    }

    func testOrdinaryStreamsAreNotAdult() {
        XCTAssertFalse(LiveChat.isAdultStream(tags: [["title", "Noderunners Radio"], ["t", "bitcoin"]]))
        // A word that merely contains an adult word is not one.
        XCTAssertFalse(LiveChat.isAdultStream(tags: [["title", "Xxxtentacion tribute"], ["summary", "nudestar telescope night"]]))
        XCTAssertFalse(LiveChat.isAdultStream(tags: [["title", "Lightning Goats"], ["summary", "pornographic-free goat feeder"]]))
        XCTAssertFalse(LiveChat.isAdultStream(tags: []))
    }

    func testEmptyLiveTextNeverBlamesNostr() {
        let cases: [(Bool, Bool, LiveChat.GlobalGate?)] = [
            (true, false, nil), (false, true, nil), (false, false, nil),
            (false, false, .everyone), (false, false, .newAccount),
            (false, false, .trusted([])), (false, false, .trusted(["a"])),
        ]
        for (followSetIsEmpty, loadFailed, gate) in cases {
            let text = LiveChat.emptyLiveText(followSetIsEmpty: followSetIsEmpty, loadFailed: loadFailed, gate: gate)
            XCTAssertFalse(text.message.contains("Nostr"), text.message)
            XCTAssertFalse(text.message.contains("already ended"), text.message)
        }
    }

    func testEmptyLiveTextSaysWhoWasAsked() {
        let following = LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: false, gate: nil)
        XCTAssertEqual(following.title, "Nobody you follow is live")
        XCTAssertEqual(following.action, .showGlobal)

        let noFollows = LiveChat.emptyLiveText(followSetIsEmpty: true, loadFailed: false, gate: nil)
        XCTAssertEqual(noFollows.action, .showGlobal)

        XCTAssertEqual(LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: false, gate: .newAccount).title,
                       "Nothing live right now")
        XCTAssertEqual(LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: false, gate: .trusted(["a"])).title,
                       "Nobody in your network is live")
        XCTAssertEqual(LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: false, gate: .trusted([])).title,
                       "Building your web of trust")
    }

    /// Only a load where no relay said anything is a connection problem.
    func testOnlyANoAnswerLoadSaysNoConnection() {
        let failed = LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: true, gate: .everyone)
        XCTAssertEqual(failed.title, "Could not reach any relay")
        XCTAssertTrue(failed.noConnection)
        XCTAssertFalse(LiveChat.emptyLiveText(followSetIsEmpty: false, loadFailed: false, gate: .everyone).noConnection)
    }
}
