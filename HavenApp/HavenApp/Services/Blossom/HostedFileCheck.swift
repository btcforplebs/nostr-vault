import Foundation

/// Asks a media server for a file it just said it stored, before its link goes
/// in anything. nostr.media answered `PUT /upload` with a full blob descriptor
/// and kept nothing, so posts went out with a dead photo (2026-12-25).
///
/// Only a lasting 404 or 410 counts against the server. No answer, a refusal or
/// a server error says nothing about the file, so the upload stands.
///
/// GET, not HEAD: a Vault answers HEAD with 404 for a file no public note names
/// yet (haven-go `relay_blob_gate.go`), which is every new photo. Only the
/// headers are read, and nothing is signed.
struct HostedFileCheck {
    enum Answer: Equatable {
        case loads
        case missing
        case unknown
    }

    /// Not the uploads' `remoteSession`: that one waits for a connection, past
    /// any timeout. Same route otherwise.
    var session: URLSession = BlossomPromptSession.shared
    /// Seconds before each repeat after a 404: about 5 in all.
    var pauses: [TimeInterval] = [0.5, 1, 1.5, 2]
    /// Seconds one request may stay silent.
    var timeout: TimeInterval = 10
    /// A home or mesh link never goes in a post, and a Vault answers 404 over
    /// the mesh until the note is out, so those aren't asked.
    var applies: @Sendable (URL) -> Bool = { PublicMediaLink.opensForEveryone($0) }

    /// False only when the server says, every time, that it doesn't have the file.
    func keeps(_ link: URL) async -> Bool {
        await settle(link) != .missing
    }

    /// The answer once a late file has had its time: `.missing` only when the
    /// server says so every time, `.unknown` when there is no telling.
    func settle(_ link: URL) async -> Answer {
        guard applies(link) else { return .unknown }
        // Never the plain link while the file may only be late: a server's cache
        // would keep that 404 for readers (Azzamo 4 hours, Primal a minute).
        var answer = await ask(Self.pastCache(link))
        guard answer == .missing else { return answer }
        for pause in pauses {
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            guard !Task.isCancelled else { return .unknown }
            answer = await ask(Self.pastCache(link))
            guard answer == .missing else { return answer }
        }
        // For a server that has the file but refuses a query it doesn't know.
        return await ask(link)
    }

    func ask(_ link: URL) async -> Answer {
        var request = URLRequest(url: link, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            return Self.answer(status: (response as? HTTPURLResponse)?.statusCode)
        } catch {
            return .unknown
        }
    }

    static func answer(status: Int?) -> Answer {
        switch status {
        case .some(200...299): return .loads
        case 404, 410: return .missing
        default: return .unknown
        }
    }

    /// `link` with a throwaway query, new each time: a cached 404 is neither
    /// read (nostr.media's CDN repeats one for 15 seconds) nor left behind.
    static func pastCache(_ link: URL) -> URL {
        guard var parts = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return link }
        let fresh = "nv=" + UUID().uuidString.prefix(8)
        parts.percentEncodedQuery = parts.percentEncodedQuery.map { $0.isEmpty ? fresh : $0 + "&" + fresh } ?? fresh
        return parts.url ?? link
    }
}
