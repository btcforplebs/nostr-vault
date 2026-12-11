import Foundation

/// Learns what a bare Blossom link (`https://host/<sha256>`, no extension,
/// no `imeta`) is, so a group bubble can show it as a photo or video
/// (ChatMediaTypes). It asks for the first byte with a ranged GET and reads
/// Content-Type: some Blossom servers answer HEAD 404 for a blob they serve
/// (logen.btcforplebs.com, 2026-12-06). Groups only: a NIP-29 group is not
/// sealed, and the bubble would load the photo anyway. Kept for the session.
/// A probe that failed (no answer, an error status) is not kept: the link is
/// asked about once more after a pause, then when its bubble next appears,
/// up to `MediaLoadRetry.probeAttempts` times. Before, one failed probe left
/// the link as text until the app restarted.
@MainActor
final class ChatMediaTypeProbe: ObservableObject {
    static let shared = ChatMediaTypeProbe()

    /// url → MIME type for links already asked about ("" when the server didn't say).
    @Published private(set) var types: [String: String] = [:]
    private var inFlight = Set<String>()
    /// url → probes that failed.
    private var failures: [String: Int] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    /// Starts a lookup for each link not asked about yet.
    func probe(_ urls: [URL]) {
        for url in urls {
            let key = url.absoluteString
            guard types[key] == nil, MediaLoadRetry.probesAgain(afterFailures: failures[key] ?? 0),
                  inFlight.insert(key).inserted else { continue }
            Task { [weak self] in
                let result = await Self.ask(url, session: self?.session ?? .shared)
                guard let self else { return }
                self.inFlight.remove(key)
                switch result {
                case .type(let mime): self.types[key] = mime
                case .noType: self.types[key] = ""
                case .failed:
                    let failed = (self.failures[key] ?? 0) + 1
                    self.failures[key] = failed
                    // The first failure asks again by itself; later ones wait for the bubble to appear again.
                    guard MediaLoadRetry.retriesItself(afterFailures: failed) else { return }
                    try? await Task.sleep(nanoseconds: UInt64(MediaLoadRetry.autoRetryDelay * 1_000_000_000))
                    self.probe([url])
                }
            }
        }
    }

    nonisolated private static func ask(_ url: URL, session: URLSession) async -> MediaLoadRetry.ProbeResult {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await session.data(for: request) else {
            return MediaLoadRetry.probeResult(status: nil, contentType: nil)
        }
        let http = response as? HTTPURLResponse
        return MediaLoadRetry.probeResult(status: http?.statusCode, contentType: http?.value(forHTTPHeaderField: "Content-Type"))
    }
}
