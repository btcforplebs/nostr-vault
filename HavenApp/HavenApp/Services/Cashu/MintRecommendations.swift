import Foundation

/// The mints the built-in wallet's set-up offers (A3; RESEARCH/
/// NV_WALLET_MINT_ONBOARDING_2026_12_11.md Option B, Logen 2026-11-25: "no
/// single default, show a list with trust, let the user pick").
/// - Trust: how many people you follow recommend the mint (NIP-87 kind 38000
///   recommendations with `k` 38172, the mint's URL in a `u` tag).
/// - A small vetted fallback list (checked live 2026-12-11: NUT-04/05 bolt11
///   in sat, NUT-07/11/12) carries a "Suggested" badge, so someone who follows
///   nobody who recommends mints still has a list.
/// Nothing is ever pre-picked. Pure, so CashuWalletTests checks it.
/// Android twin: `service/cashu/MintRecommendations.kt` (D3).
enum MintRecommendations {
    /// NIP-87 recommendation, and the Cashu mint announcement it points at.
    static let recommendationKind = 38000
    static let cashuMintKind = 38172

    /// Coinos is left out: its info lists no mint or melt methods.
    static let suggested: [String] = [
        "https://mint.minibits.cash/Bitcoin",
        "https://mint.macadamia.cash",
        "https://mint.cubabitcoin.org",
    ]

    /// Known names for the suggested mints, until the mint's own info answers.
    static let suggestedNames: [String: String] = [
        "https://mint.minibits.cash/Bitcoin": "Minibits mint",
        "https://mint.macadamia.cash": "macadamia Mint",
        "https://mint.cubabitcoin.org": "Mint Cuba Bitcoin",
    ]

    struct Row: Equatable, Identifiable {
        var url: String
        var name: String
        /// People you follow who recommend it.
        var recommenders: Int
        var suggested: Bool
        var id: String { url }

        /// "N people you follow recommend it", or nil when nobody does.
        var trustLine: String? {
            switch recommenders {
            case 0: return nil
            case 1: return "1 person you follow recommends it"
            default: return "\(recommenders) people you follow recommend it"
            }
        }
    }

    /// One recommendation event, as much of it as the count needs.
    struct Recommendation: Equatable {
        var author: String
        var tags: [[String]]
    }

    /// The engine's NormalizeMintURL (haven-go/wallet/client.go): https only
    /// (http for loopback), no user/query/fragment, host lower-cased, no
    /// trailing slash. nil when it isn't a mint URL.
    static func normalize(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://"), !text.isEmpty { text = "https://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        switch parts.scheme?.lowercased() {
        case "https": break
        case "http" where ["127.0.0.1", "localhost", "::1"].contains(host): break
        default: return nil
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host
        guard var out = parts.string else { return nil }
        while out.hasSuffix("/") { out.removeLast() }
        return out
    }

    /// Per normalized mint URL, how many distinct `follows` recommend it.
    /// Only recommendations of Cashu mints count (`k` 38172), and only from
    /// people you follow; one person counts once per mint however many
    /// events or `u` tags they sent.
    static func counts(_ recs: [Recommendation], follows: Set<String>) -> [String: Int] {
        var who: [String: Set<String>] = [:]
        for rec in recs where follows.contains(rec.author.lowercased()) {
            guard rec.tags.contains(where: { $0.count >= 2 && $0[0] == "k" && $0[1] == "\(cashuMintKind)" }) else { continue }
            for tag in rec.tags where tag.count >= 2 && tag[0] == "u" {
                guard let url = normalize(tag[1]) else { continue }
                who[url, default: []].insert(rec.author.lowercased())
            }
        }
        return who.mapValues(\.count)
    }

    /// The list the set-up screen shows: recommended mints by count (most
    /// first), then the suggested ones nobody you follow recommends, by
    /// their order here. `names` fills in names a mint's info gave.
    static func rows(counts: [String: Int], names: [String: String] = [:], limit: Int = 8) -> [Row] {
        let recommended = counts.filter { $0.value > 0 }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .map(\.key)
        var urls: [String] = Array(recommended.prefix(limit))
        for url in suggested where !urls.contains(url) { urls.append(url) }
        return urls.map { url in
            Row(url: url, name: names[url] ?? suggestedNames[url] ?? displayHost(url),
                recommenders: counts[url] ?? 0, suggested: suggested.contains(url))
        }
    }

    /// "mint.example.com/path" for a mint without a known name.
    static func displayHost(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    /// Whether Create may run: at least one mint chosen (never a wallet
    /// with no mint).
    static func canCreate(chosen: Set<String>) -> Bool { !chosen.isEmpty }
}
