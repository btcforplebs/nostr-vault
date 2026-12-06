import Foundation

/// Learns what a bare Blossom link (`https://host/<sha256>`, no extension,
/// no `imeta`) is, so a group bubble can show it as a photo or video
/// (ChatMediaTypes). It asks for the first byte with a ranged GET and reads
/// Content-Type: some Blossom servers answer HEAD 404 for a blob they serve
/// (logen.btcforplebs.com, 2026-12-06). Groups only: a NIP-29 group is not
/// sealed, and the bubble would load the photo anyway. Kept for the session.
@MainActor
final class ChatMediaTypeProbe: ObservableObject {
    static let shared = ChatMediaTypeProbe()

    /// url → MIME type for links already asked about ("" when the server didn't say).
    @Published private(set) var types: [String: String] = [:]
    private var inFlight = Set<String>()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    /// Starts a lookup for each link not asked about yet.
    func probe(_ urls: [URL]) {
        for url in urls {
            let key = url.absoluteString
            guard types[key] == nil, inFlight.insert(key).inserted else { continue }
            Task { [weak self] in
                let mime = await Self.contentType(of: url, session: self?.session ?? .shared)
                guard let self else { return }
                self.inFlight.remove(key)
                self.types[key] = mime ?? ""
            }
        }
    }

    nonisolated private static func contentType(of url: URL, session: URLSession) async -> String? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let type = http.value(forHTTPHeaderField: "Content-Type") else { return nil }
        let mime = type.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return mime.isEmpty ? nil : mime
    }
}
