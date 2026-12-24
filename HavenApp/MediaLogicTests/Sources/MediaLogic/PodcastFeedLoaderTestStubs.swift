import Foundation

// Stand-ins for what PodcastFeedLoader and MeshignSignIn call but that cannot
// build here (the Go engine, services with app state).

/// A fixed key pair, in the engine's "secret:public" form.
func GenerateKeyPairC() -> UnsafeMutablePointer<CChar>? {
    strdup(String(repeating: "11", count: 32) + ":" + String(repeating: "cd", count: 32))
}

@MainActor
final class PodcastSubscriptionStore {
    static let shared = PodcastSubscriptionStore()
    func contains(_ item: PodcastSubscription) -> Bool { false }
}

enum LinkPreviewService {
    static let metricsWait: TimeInterval = 2

    static func readPrefix(of bytes: URLSession.AsyncBytes, limit: Int, deadline: TimeInterval) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }
}
