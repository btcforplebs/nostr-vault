import CryptoKit
import XCTest
@testable import MediaLogic

final class NWCReplyTests: XCTestCase {
    private let wallet = String(repeating: "ab", count: 32)
    private let request = String(repeating: "cd", count: 32)
    private let preimage = String(repeating: "11", count: 32)
    private let allSigs: ([String: Any]) -> Bool = { _ in true }

    /// A bolt11 that carries `hashHex` as its payment hash. Checksum and
    /// signature are filler: Bolt11.paymentHash only reads the `p` field.
    private func invoice(hashHex: String) -> String {
        let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
        var bits: [Bool] = []
        var i = hashHex.startIndex
        while i < hashHex.endIndex {
            let next = hashHex.index(i, offsetBy: 2)
            let byte = UInt8(hashHex[i..<next], radix: 16)!
            for b in (0..<8).reversed() { bits.append(byte >> b & 1 == 1) }
            i = next
        }
        bits += [false, false, false, false] // 256 bits -> 52 words
        var words: [Int] = Array(repeating: 0, count: 7) + [1, 1, 20]
        for w in stride(from: 0, to: bits.count, by: 5) {
            words.append(bits[w..<w + 5].reduce(0) { $0 << 1 | ($1 ? 1 : 0) })
        }
        words += Array(repeating: 0, count: 104 + 6)
        return "lnbc1" + String(words.map { charset[$0] })
    }

    private func sha(_ hex: String) -> String {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let n = hex.index(i, offsetBy: 2)
            bytes.append(UInt8(hex[i..<n], radix: 16)!)
            i = n
        }
        return SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    private func event(author: String? = nil, eTag: String? = nil, kind: Int = 23195, content: String = "x") -> [String: Any] {
        ["kind": kind, "pubkey": author ?? wallet, "tags": [["e", eTag ?? request]], "content": content]
    }

    private func answer(_ ev: [String: Any], invoice inv: String? = nil,
                        sig: @escaping ([String: Any]) -> Bool = { _ in true },
                        payload: String) -> NWCReply.PayAnswer {
        NWCReply.payAnswer(ev, walletPubkey: wallet, requestId: request,
                           invoice: inv ?? invoice(hashHex: sha(preimage)),
                           sigValid: sig, decrypt: { _ in payload })
    }

    func testInvoiceFixtureReadsBack() {
        XCTAssertEqual(Bolt11.paymentHash(invoice(hashHex: sha(preimage))), sha(preimage))
    }

    func testReplyMustComeFromWalletTagRequestAndBeSigned() {
        XCTAssertTrue(NWCReply.isReply(event(), walletPubkey: wallet, requestId: request, sigValid: allSigs))
        XCTAssertFalse(NWCReply.isReply(event(author: String(repeating: "ee", count: 32)), walletPubkey: wallet, requestId: request, sigValid: allSigs))
        XCTAssertFalse(NWCReply.isReply(event(eTag: String(repeating: "ff", count: 32)), walletPubkey: wallet, requestId: request, sigValid: allSigs))
        XCTAssertFalse(NWCReply.isReply(event(kind: 23194), walletPubkey: wallet, requestId: request, sigValid: allSigs))
        XCTAssertFalse(NWCReply.isReply(event(), walletPubkey: wallet, requestId: request, sigValid: { _ in false }))
        var untagged = event(); untagged["tags"] = [[String]]()
        XCTAssertFalse(NWCReply.isReply(untagged, walletPubkey: wallet, requestId: request, sigValid: allSigs))
    }

    func testPreimageMustHashToInvoice() {
        let good = #"{"result":{"preimage":"\#(preimage)"}}"#
        XCTAssertEqual(answer(event(), payload: good), .paid(preimage: preimage))
        let other = String(repeating: "22", count: 32)
        XCTAssertEqual(answer(event(), payload: #"{"result":{"preimage":"\#(other)"}}"#), .unproven)
        XCTAssertEqual(answer(event(), payload: #"{"result":{"preimage":"zz"}}"#), .unproven)
        XCTAssertEqual(answer(event(), invoice: "lnbc1garbage", payload: good), .unproven)
    }

    func testForeignOrUnsignedRepliesAreIgnoredNotPaid() {
        let good = #"{"result":{"preimage":"\#(preimage)"}}"#
        XCTAssertEqual(answer(event(author: String(repeating: "ee", count: 32)), payload: good), .ignore)
        XCTAssertEqual(answer(event(eTag: String(repeating: "ff", count: 32)), payload: good), .ignore)
        XCTAssertEqual(answer(event(), sig: { _ in false }, payload: good), .ignore)
    }

    /// A junk reply after pay_invoice went out must not end the wait as a
    /// plain failure (that put Send back and let a retry pay a second invoice).
    func testUnreadableReplyKeepsWaiting() {
        let ev = event()
        let failing = NWCReply.payAnswer(ev, walletPubkey: wallet, requestId: request,
                                         invoice: invoice(hashHex: sha(preimage)), sigValid: allSigs,
                                         decrypt: { _ in throw NSError(domain: "t", code: 1) })
        XCTAssertEqual(failing, .ignore)
        XCTAssertEqual(answer(ev, payload: "not json"), .ignore)
    }

    func testWalletErrorAndEmptyResult() {
        XCTAssertEqual(answer(event(), payload: #"{"error":{"code":"INSUFFICIENT_BALANCE","message":"no funds"}}"#),
                       .walletError(code: "INSUFFICIENT_BALANCE", message: "no funds"))
        XCTAssertEqual(answer(event(), payload: #"{"error":{"message":"hmm"}}"#), .walletError(code: nil, message: "hmm"))
        XCTAssertEqual(answer(event(), payload: #"{"result":{}}"#), .unproven)
    }

    func testSearchGateDropsEventsThatFailVerification() {
        let ev: [String: Any] = ["id": "a", "pubkey": wallet, "kind": 0, "content": "{}"]
        XCTAssertFalse(SearchEventGate.accepts(ev, verify: { _ in false }))
        XCTAssertTrue(SearchEventGate.accepts(ev, verify: { _ in true }))
    }

    /// Only a code that proves nothing was paid may put Send back. Timeouts,
    /// internal errors, unknown or missing codes may hide a payment still
    /// going through, and a retry would pay a second invoice.
    func testOnlyKnownFailedCodesAllowARetry() {
        for code in ["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED",
                     "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION", "payment_failed"] {
            XCTAssertTrue(NWCReply.paymentRefused(code: code), code)
        }
        for code in ["INTERNAL", "OTHER", "NOT_FOUND", "TIMEOUT", "PAYMENT_PENDING", "", "SOMETHING_NEW"] {
            XCTAssertFalse(NWCReply.paymentRefused(code: code), code)
        }
        XCTAssertFalse(NWCReply.paymentRefused(code: nil))
    }

    func testErrorCodeIsCarriedThrough() {
        let reply = answer(event(), payload: #"{"error":{"code":"internal","message":"timed out"}}"#)
        XCTAssertEqual(reply, .walletError(code: "INTERNAL", message: "timed out"))
        if case .walletError(let code, _) = reply { XCTAssertFalse(NWCReply.paymentRefused(code: code)) }
    }

    /// The "!" in NWCError.mayStillSettle: a wallet error may still settle
    /// unless its code proves a refusal. Dropping the negation (or treating a
    /// missing code as refused) would put Send back on a payment in flight.
    func testWalletErrorMayStillSettleIsTheNegationOfRefused() {
        for code in ["INTERNAL", "OTHER", "NOT_FOUND", "SOMETHING_NEW", ""] {
            XCTAssertTrue(NWCReply.walletErrorMayStillSettle(code: code), code)
        }
        XCTAssertTrue(NWCReply.walletErrorMayStillSettle(code: nil))
        for code in ["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "unauthorized"] {
            XCTAssertFalse(NWCReply.walletErrorMayStillSettle(code: code), code)
        }
    }
}
