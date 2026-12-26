import Foundation

/// Asks a paired device that copies from this one to catch up now: POST
/// /copy/v2/nudge (haven-go copyv2_nudge.go), signed by this device's mesh
/// key, never the account key. Its app then starts the catch-up, due or not,
/// which moves notes both ways. The Mac's new trust rank uses it too.
@MainActor
enum MeshCopyNudge {
    enum Answer: Equatable {
        case asked
        /// It holds no finished copy from this device.
        case notCopying
        case unreachable
    }

    static func ask(_ npub: String) async -> Answer {
        guard let base = await MeshCopyV2Service.base(npub).flatMap(URL.init(string:)),
              let url = MeshRankNudge.nudgeURL(base: base),
              let tags = MeshRankNudge.tags(base: base, receiver: npub),
              let auth = MeshKeySigner.authorization(kind: 27235, content: "", tags: tags) else { return .unreachable }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Nostr \(auth)", forHTTPHeaderField: "Authorization")
        // Never log the URL: its path holds the ingress token.
        switch ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode {
        case 204: return .asked
        case 404: return .notCopying
        default: return .unreachable
        }
    }
}
