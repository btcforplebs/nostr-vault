import Combine
import Foundation

/// The Groups feed's one connection, to the chosen relay. Everything the
/// feed wants (posts, live, older pages, quoted posts) is asked on it, so
/// the relay sees one line and nothing else is dialled. Signs in only where
/// the group chats do (`answerRelayAuth`).
@MainActor
final class GroupsFeedLine {
    enum Frame {
        case event([String: Any])
        /// Everything asked for came in.
        case end
        case closed(String)
    }

    let address: String
    private let client = WebSocketClient()
    private let queue: DispatchQueue
    private let onOpen: () -> Void
    private var watching = Set<AnyCancellable>()
    /// Sent on every open, in order: the feeds that stay on.
    private var standing: [(sub: String, text: String)] = []
    /// One-time questions not answered yet, sent again after a drop.
    private var asked: [(sub: String, text: String)] = []
    private(set) var isOpen = false

    /// `onOpen` runs on `queue` on every connect, before anything is asked;
    /// `onFrame` too. `onFailed` runs on the main thread.
    init(address: String, queue: DispatchQueue, onOpen: @escaping () -> Void, onFrame: @escaping (String, Frame) -> Void,
         onFailed: @escaping @MainActor () -> Void) {
        self.address = address
        self.queue = queue
        self.onOpen = onOpen
        client.isTemporary = true
        client.answerRelayAuth()
        client.messageSubject
            .receive(on: queue)
            .sink { [weak client] text in
                guard let (type, json) = RelayFrame.parse(text), json.count >= 2, let sub = json[1] as? String else { return }
                switch type {
                case "EVENT": if json.count >= 3, let event = json[2] as? [String: Any] { onFrame(sub, .event(event)) }
                case "EOSE": onFrame(sub, .end)
                case "CLOSED":
                    // Refused until we sign in, and signing is under way: wait.
                    if client?.closedAwaitsSignIn("CLOSED", sub) == true { return }
                    onFrame(sub, .closed(json.count >= 3 ? json[2] as? String ?? "" : ""))
                default: break
                }
            }
            .store(in: &watching)
        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if state != .connected { self.isOpen = false }
                    if state == .error { onFailed() }
                }
            }
            .store(in: &watching)
    }

    /// Asked now and on every reconnect.
    func keep(_ sub: String, _ filters: [[String: Any]]) {
        guard let text = Self.req(sub, filters) else { return }
        standing.append((sub, text))
        if isOpen { client.send(text: text) }
    }

    /// Asks a standing question again on the open line.
    func renew(_ sub: String) {
        guard isOpen, let text = standing.first(where: { $0.sub == sub })?.text else { return }
        client.send(text: text)
    }

    /// Asked once; `done` when it was answered.
    func ask(_ sub: String, _ filters: [[String: Any]]) {
        guard let text = Self.req(sub, filters) else { return }
        asked.append((sub, text))
        if isOpen { client.send(text: text) }
    }

    func done(_ sub: String) {
        guard let at = asked.firstIndex(where: { $0.sub == sub }) else { return }
        asked.remove(at: at)
        if isOpen { client.send(text: #"["CLOSE","\#(sub)"]"#) }
    }

    func open() {
        guard let url = URL(string: address) else { return }
        client.keepOpen(url, wanted: { [weak self] in self != nil }, ask: { [weak self] client in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isOpen = true
                self.queue.async(execute: self.onOpen)
                for (_, text) in self.standing + self.asked { client.send(text: text) }
            }
        })
        .store(in: &watching)
    }

    func close() {
        watching.removeAll()
        client.disconnect()
    }

    private static func req(_ sub: String, _ filters: [[String: Any]]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", sub] + filters as [Any]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
