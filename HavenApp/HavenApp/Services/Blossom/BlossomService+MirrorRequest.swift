import Foundation

extension BlossomService {
    enum MirrorReply: Equatable {
        case hosted(URL)
        /// The server doesn't do BUD-04: upload the file instead.
        case unsupported
        case refused(Int)
        case failed
    }

    /// BUD-04 `PUT /mirror` `{url}`: asks `server` to fetch a blob another
    /// server already has, so a big file goes up from this device once. The
    /// same 24242 upload authorisation (`x` = hash) the upload used.
    func mirrorRequest(server: String, from source: URL, sha256: String, authBase64: String) async -> MirrorReply {
        guard let base = URL(string: server), base.scheme?.lowercased() == "https" else { return .failed }
        var request = URLRequest(url: base.appendingPathComponent("mirror"))
        request.httpMethod = "PUT"
        request.setValue("Nostr \(authBase64)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["url": source.absoluteString])
        request.timeoutInterval = 120
        do {
            let (body, response) = try await remoteSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (200...201).contains(status) {
                if let url = BlossomUploadReply.hostedURL(body: body, server: base, sha256: sha256, onDeviceRelay: false) {
                    guard await HostedFileCheck().keeps(url) else {
                        appLog("mirror to \(server) — it said it stored \(sha256.prefix(8)), but \(url.absoluteString) isn't there; counted as failed", level: "WARN")
                        return .failed
                    }
                    return .hosted(url)
                }
                return .failed
            }
            if [404, 405, 501].contains(status) { return .unsupported }
            BlossomRefusals.shared.record(sha256: sha256, server: server, status: status,
                                          reason: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Reason"))
            return .refused(status)
        } catch {
            appLog("mirror to \(server) failed: \(error.localizedDescription)", level: "WARN")
            return .failed
        }
    }
}
