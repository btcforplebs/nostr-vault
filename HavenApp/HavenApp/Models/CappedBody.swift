import Foundation

/// Reads a response body up to a size cap. Small JSON answers (a relay's
/// NIP-11 document, a voice-room pass) never need more than a few KB, so a
/// server that keeps sending is cut off instead of filling memory.
enum CappedBody {
    /// The cap for small JSON answers.
    static let smallJSON = 64 * 1024

    /// The bytes of `stream`, or nil once it passes `max` bytes.
    static func collect<S: AsyncSequence>(_ stream: S, max: Int) async throws -> Data? where S.Element == UInt8 {
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count > max { return nil }
        }
        return data
    }

    /// A session whose whole request (not just each quiet gap) ends after
    /// `seconds`, so a slow drip can't keep it open.
    static func session(seconds: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        return URLSession(configuration: config)
    }

    /// GET `request` and read at most `max` bytes of its body. nil on a
    /// network failure or an answer over the cap (or one that says it is).
    static func fetch(_ request: URLRequest, max: Int = smallJSON, seconds: TimeInterval) async -> (Data, HTTPURLResponse)? {
        let session = session(seconds: seconds)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.expectedContentLength > Int64(max) { bytes.task.cancel(); return nil }
        // nil for a read error or an answer past the cap.
        guard let data = try? await collect(bytes, max: max) else { bytes.task.cancel(); return nil }
        return (data, http)
    }
}
