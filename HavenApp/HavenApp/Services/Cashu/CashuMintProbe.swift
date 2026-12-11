import Foundation

/// A mint's NUT-06 info (`GET <mint>/v1/info`), read before the wallet
/// exists so the set-up screen can show a pasted mint's name and whether it
/// takes sats (design §2: "Paste an https:// mint URL. Show its NUT-06 name
/// and the units it supports. We support sat only."). The engine checks the
/// mint again, keysets too, when Create adds it (`add_mint`).
/// Android twin: `service/cashu/CashuMintProbe.kt` (D3).
enum CashuMintProbe {
    struct Info: Equatable {
        var url: String
        var name: String
        /// Has an active sat keyset, as the engine requires.
        var takesSats: Bool
    }

    enum Failure: Error, Equatable {
        case notAMintURL, unreachable, notAMint
    }

    /// The plain line for a failed check.
    static func line(_ failure: Failure) -> String {
        switch failure {
        case .notAMintURL: return "That isn't a mint URL. It should start with https://."
        case .unreachable: return "Couldn't reach that mint. Check the URL and try again."
        case .notAMint: return "That address didn't answer like a Cashu mint."
        }
    }

    /// Reads the info JSON: the mint's name. Pure, so CashuWalletTests checks it.
    /// Not whether it takes sats: many mints (Coinos, the engine's test
    /// mint) send `"methods": null` in NUT-04/05, so that comes from the
    /// keysets instead (`hasSatKeyset`, Tom's D3 finding).
    static func parseName(_ data: Data, url: String) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["nuts"] != nil else { return nil }
        let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? MintRecommendations.displayHost(url) : name
    }

    /// The engine's activeKeyset rule (haven-go/wallet/keyset.go): an active
    /// keyset in unit "sat" in `GET /v1/keysets`. nil when it isn't a
    /// keysets reply. Pure, so CashuWalletTests checks it.
    static func hasSatKeyset(_ data: Data) -> Bool? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sets = obj["keysets"] as? [[String: Any]] else { return nil }
        return sets.contains { ($0["active"] as? Bool) == true && ($0["unit"] as? String) == "sat" }
    }

    static func check(_ raw: String, session: URLSession = .shared) async -> Result<Info, Failure> {
        guard let url = MintRecommendations.normalize(raw),
              let infoURL = URL(string: url + "/v1/info"), let setsURL = URL(string: url + "/v1/keysets") else {
            return .failure(.notAMintURL)
        }
        async let info = get(infoURL, session: session)
        async let sets = get(setsURL, session: session)
        guard let infoData = await info else { return .failure(.unreachable) }
        guard let name = parseName(infoData, url: url),
              let setsData = await sets, let sat = hasSatKeyset(setsData) else { return .failure(.notAMint) }
        return .success(Info(url: url, name: name, takesSats: sat))
    }

    /// The body of a 200 answer, or nil.
    private static func get(_ url: URL, session: URLSession) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
