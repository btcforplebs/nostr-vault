import Foundation

/// Loads a link preview's og:image under the same rule as the page
/// (LinkPreviewService): the name must pass `PrivateHostGuard`, and the
/// address URLSession actually connected to, on every hop, must be public,
/// so a name that rebinds to loopback or the LAN after the check gets no
/// image. The page picks this URL, so it is as untrusted as the page.
/// Android twin: the card's image load in LinkPreviewCard.kt should match.
enum PeerCheckedImageFetch {
    /// Larger than any sane 72-pt thumbnail source.
    static let maxBytes = 5_000_000

    /// The name check: a public http(s) URL whose host resolves only to public addresses.
    static func nameAllowed(_ url: URL) -> Bool {
        guard PrivateHostGuard.allows(url), let host = url.host else { return false }
        return PrivateHostGuard.resolvesPublic(host)
    }

    /// The image bytes, or nil when the name, the connected peer or the reply fails.
    static func data(from url: URL, session: URLSession,
                     nameCheck: (URL) -> Bool = nameAllowed) async -> Data? {
        guard nameCheck(url) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.httpShouldHandleCookies = false
        let check = PeerCheckingDelegate()
        guard let (data, response) = try? await session.data(for: request, delegate: check) else { return nil }
        return accept(data, response, peersPublic: check.peersWerePublic)
    }

    /// Keeps the bytes only for a public peer, a 2xx reply and a size in range.
    static func accept(_ data: Data, _ response: URLResponse, peersPublic: Bool) -> Data? {
        guard peersPublic, let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }
}
