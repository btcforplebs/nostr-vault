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
        let ids = frames.map(\.id)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1000)
        var acks: [(id: String, accepted: Bool, message: String)] = []
        do {
            for frame in frames { try await task.send(.string(frame.frame)) }
            while acks.count < ids.count, Date() < deadline {
                let left = deadline.timeIntervalSinceNow
                guard let message = try await receive(task, within: left) else { break }
                if case let .string(text) = message, let ack = FipsNodeRelayPush.ack(text), ids.contains(ack.id),
                   !acks.contains(where: { $0.id == ack.id }) {
                    acks.append(ack)
                }
            }
        } catch {
            return .success(FipsNodeRelayPush.result(ids: ids, acks: acks, error: "over FIPS Node: \(error.localizedDescription)"))
        }
        let missing = acks.count < ids.count ? "the browser vault did not answer every note in time" : nil
        return .success(FipsNodeRelayPush.result(ids: ids, acks: acks, error: missing))
    }

    /// One message, or nil once `seconds` pass.
    private static func receive(_ task: URLSessionWebSocketTask, within seconds: TimeInterval) async throws -> URLSessionWebSocketTask.Message? {
        guard seconds > 0 else { return nil }
        return try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message?.self) { group in
            group.addTask { try await task.receive() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
#endif
