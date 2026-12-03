import Foundation

/// Who reaches the Messages inbox. A gift-wrapped DM is signed by a throwaway
/// key, so the relay stores every wrap tagged to you whoever sent it; only the
/// opened message names the person, and this check runs on that real sender.
///
/// A conversation is in the inbox when the other person is in your Web of
/// Trust out to the Message Requests hop count (`trusted(hops:...)`, 1-5,
/// Logen 2026-12-02; one rule on every platform) or when you have written to
/// them. Following you is not trust: anyone can
/// follow anyone. Everyone else waits under Requests, unread but silent, and
/// answering moves the conversation into the inbox.
///
/// Fails closed: with no trust graph yet, only conversations you took part in
/// reach the inbox.
enum DMTrust {
    /// The Message Requests hop count: where it is kept and what it can be.
    static let hopsKey = "dmTrustHops"
    static let hopsRange = 1...5
    static let defaultHops = 2

    /// A saved count held to 1-5; anything else (or nothing saved) is 2.
    static func hops(saved: Int?) -> Int {
        guard let saved, hopsRange.contains(saved) else { return defaultHops }
        return saved
    }

    /// Everyone `hops` or fewer hops from you, lowercase hex:
    /// 1 = the people you follow; 2 adds your web (the relay's, built from
    /// your follows' follows) and the rank file's ring 2; 3-5 add the desktop
    /// Vault's rank rings out to `hops`. With no rank file, 3-5 reach as far
    /// as 2 does: nothing claims a ring it does not know.
    static func trusted(hops raw: Int, follows: some Sequence<String>, web: Set<String>,
                        rankHops: [String: Int]) -> Set<String> {
        let hops = min(max(raw, hopsRange.lowerBound), hopsRange.upperBound)
        var out = Set(follows.map { $0.lowercased() })
        guard hops >= 2 else { return out }
        out.formUnion(web.map { $0.lowercased() })
        for (pubkey, hop) in rankHops where hop >= 2 && hop <= hops { out.insert(pubkey.lowercased()) }
        return out
    }

    /// "Inbox: people you follow" … "Inbox: up to 5 hops out".
    static func hopsText(_ hops: Int) -> String {
        switch hops {
        case 1: return "People you follow"
        case 2: return "Up to 2 hops (people they follow)"
        default: return "Up to \(hops) hops"
        }
    }

    static func isInbox(counterparty: String, youWrote: Bool,
                        trusted: Set<String>, own: Set<String>) -> Bool {
        if youWrote { return true }
        let key = counterparty.lowercased()
        if own.contains(where: { $0.lowercased() == key }) { return true }
        // A room (DMRoom) is in the inbox when anyone in it is trusted.
        return DMRoom.anyMember(of: counterparty, in: trusted)
    }

    /// Splits conversations into the inbox and Requests, keeping their order.
    static func split<C>(_ conversations: [C], trusted: Set<String>, own: Set<String>,
                         counterparty: (C) -> String,
                         youWrote: (C) -> Bool) -> (inbox: [C], requests: [C]) {
        var inbox: [C] = []
        var requests: [C] = []
        for c in conversations {
            if isInbox(counterparty: counterparty(c), youWrote: youWrote(c), trusted: trusted, own: own) {
                inbox.append(c)
            } else {
                requests.append(c)
            }
        }
        return (inbox, requests)
    }
}
