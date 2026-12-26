import Combine
import Foundation

/// The relay page's connection: REQs only, and it never signs in
/// (`GroupSocket`, the groups' own, does where the account is a member).
/// A few tries, then it gives up; the page says so.
@MainActor
final class RelayPageSocket {
    var onFrame: ((GroupSocket.Frame) -> Void)?
    var onGivenUp: (() -> Void)?

    private let url: String
    private var client: WebSocketClient?
    private var watching = Set<AnyCancellable>()
    /// Sent again after a reconnect.
    private var asked: [(id: String, frame: String)] = []
    private var tries = 0
    private var retry: Task<Void, Never>?
    private static let maxTries = 4
    private static let parseQueue = DispatchQueue(label: "nv.relaypage.parse", qos: .userInitiated)

    init(url: String) { self.url = url }

    func ask(_ id: String, _ filters: [[String: Any]]) {
        guard let frame = GroupSocket.frame(["REQ", id] + filters) else { return }
        asked.removeAll { $0.id == id }
        asked.append((id, frame))
        if client?.connectionState == .connected { client?.send(text: frame) }
    }

    func open() {
        guard let target = URL(string: url) else { return }
        watching.removeAll()
        client?.disconnect()
        let client = WebSocketClient()
        self.client = client
        client.messageSubject
            .receive(on: Self.parseQueue)
            .compactMap(GroupSocket.parse)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frame in self?.onFrame?(frame) }
            .store(in: &watching)
        var dialled = false
        client.$connectionState
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .connecting: dialled = true
                case .connected:
                    dialled = true
                    self.tries = 0
                    for ask in self.asked { self.client?.send(text: ask.frame) }
                case .disconnected, .error:
                    if dialled || state == .error { self.again() }
                }
            }
            .store(in: &watching)
        client.connect(url: target)
    }

    func close() {
        retry?.cancel()
        retry = nil
        watching.removeAll()
        client?.disconnect()
        client = nil
        asked.removeAll()
    }

    private func again() {
        guard retry == nil, client != nil else { return }
        guard tries < Self.maxTries else { onGivenUp?(); return }
        tries += 1
        let wait = UInt64(1 << tries) * 1_000_000_000
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard let self, !Task.isCancelled else { return }
            self.retry = nil
            self.open()
        }
    }
}
