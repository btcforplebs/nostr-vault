import Foundation

/// Finds a show's feed by its `podcast:guid` in Podcast Index, for a boost
/// note whose page names no feed (Boost Me Bitch, Fountain). Needs
/// `PODCAST_INDEX_KEY` / `PODCAST_INDEX_SECRET` in the gitignored
/// Secrets.xcconfig; without them `isConfigured` is false and nothing is
/// asked. The feed it names is still read under the boost-note rules
/// (`BoostNoteResolver`): it must carry the note's GUID.
///
/// Answers, misses included, are kept in memory for the session.
actor PodcastIndexClient {
    static let shared = PodcastIndexClient()

    /// The whole call, reply included.
    static let timeout: TimeInterval = 10
    /// A `byguid` reply is about 2 KB.
    static let maxReplyBytes = 256 * 1024

    nonisolated static let credentials: PodcastIndexAPI.Credentials? = PodcastIndexAPI.Credentials(
        key: Bundle.main.object(forInfoDictionaryKey: "PodcastIndexAPIKey") as? String,
        secret: Bundle.main.object(forInfoDictionaryKey: "PodcastIndexAPISecret") as? String)

    nonisolated static var isConfigured: Bool { credentials != nil }

    private var answers: [String: PodcastIndexAPI.Show?] = [:]
    private var inFlight: [String: Task<PodcastIndexAPI.Show?, Never>] = [:]

    /// The show filed under `guid`, or nil (no key, no match, any error).
    func show(guid: String) async -> PodcastIndexAPI.Show? {
        let key = guid.lowercased()
        if let answer = answers[key] { return answer }
        if let task = inFlight[key] { return await task.value }
        let task = Task { await Self.fetch(guid: guid) }
        inFlight[key] = task
        let answer = await task.value
        inFlight[key] = nil
        answers[key] = answer
        return answer
    }

    private static func fetch(guid: String) async -> PodcastIndexAPI.Show? {
        guard let credentials, let url = PodcastIndexAPI.byGUIDURL(guid) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        for (name, value) in PodcastIndexAPI.headers(credentials, now: Date(), userAgent: "NostrVault/\(version)") {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let data = try await LinkPreviewService.readPrefix(of: bytes, limit: maxReplyBytes + 1, deadline: timeout)
            guard data.count <= maxReplyBytes else { return nil }
            return PodcastIndexAPI.show(in: data, guid: guid)
        } catch {
            return nil
        }
    }
}
