#if os(iOS)
import Foundation

/// Browser-relay push while FIPS Node runs: NIP-01 over a websocket to the
/// page's mesh port 80, by its `.fips` name (FIPS Node's DNS). The page's
/// door keeps only the owner's own signed events (web-relay/src/fips/
/// mesh-door.js, haven-go meshOwnerEventsOnly). Nothing is signed here.
enum FipsNodeRelayPusher {
    static func push(pageNpub: String, eventsJSON: String, timeoutMs: UInt32) async -> Result<String, FipsMeshService.MeshError> {
        guard let url = FipsNodeRelayPush.pageURL(pageNpub: pageNpub, useDNS: true) else {
            return .failure(.init(message: "The browser vault's address is not an npub"))
        }
        guard let frames = FipsNodeRelayPush.frames(eventsJSON: eventsJSON) else {
            return .failure(.init(message: "No signed notes to send"))
        }
        let (acks, error) = await FipsNodeRelayPush.exchange(url: url, frames: frames,
                                                              timeout: TimeInterval(timeoutMs) / 1000)
        return .success(FipsNodeRelayPush.result(ids: frames.map(\.id), acks: acks, error: error))
    }
}
#endif
