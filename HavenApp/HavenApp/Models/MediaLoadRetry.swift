import Foundation

/// How a chat photo, video still or link probe that failed is tried again
/// (group media loading, 2026-12-11): once by itself, then on a tap. Before
/// this a load that failed once stayed failed until the chat was reopened.
enum MediaLoadRetry {
    /// Retries a failed load makes by itself before it waits for a tap.
    static let autoRetries = 1
    /// The pause before a retry it makes by itself.
    static let autoRetryDelay: TimeInterval = 2

    /// Whether a load that has now failed `failures` times tries again by itself.
    static func retriesItself(afterFailures failures: Int) -> Bool {
        failures >= 1 && failures <= autoRetries
    }

    /// How long a media download waits for the server to send more before it
    /// gives up. The system default is 60 s: a host that never answered held
    /// its spinner, and one of the few download slots, that long.
    static let downloadTimeout: TimeInterval = 20

    // MARK: - Link probe (ChatMediaTypeProbe)

    enum ProbeResult: Equatable {
        /// The server named the type.
        case type(String)
        /// The server answered and named none: asking again won't change it.
        case noType
        /// No answer, or an error status: worth asking again.
        case failed
    }

    /// What one probe learnt. `status` is nil when the request itself failed.
    static func probeResult(status: Int?, contentType: String?) -> ProbeResult {
        guard let status, (200..<300).contains(status) else { return .failed }
        let mime = contentType?.split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return mime.isEmpty ? .noType : .type(mime)
    }

    /// Probes one link gets in a session, failures included.
    static let probeAttempts = 3

    /// Whether a link whose probe has failed `failures` times is asked about again.
    static func probesAgain(afterFailures failures: Int) -> Bool {
        failures < probeAttempts
    }
}
