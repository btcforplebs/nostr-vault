import Foundation

// Stand-ins for what BlossomService's upload names but that cannot build here
// (the signer). The tests pass their own authorisation, so nothing is signed.

final class NostrService {
    static let shared = NostrService()
    func signEventAsync(kind: Int, content: String, tags: [[String]]) async -> NostrEvent? { nil }
}

extension BlossomService {
    func makeUploadAuth(sha256: String) async -> String? { nil }

    /// Loopback by its IPv6 address too, unlike the app: the tests' stub server
    /// sits there and stands in for an outside server, over plain http.
    func isLocalhost(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "0.0.0.0", "::1"].contains(url.host?.lowercased() ?? "")
    }
}
