import Combine
import Foundation

/// Reads one relay for as long as its page (`GroupRelayView`) is open: the
/// groups it lists, the open ones' newest message, who is in voice, and who
/// is streaming. On a socket of its own that never signs in, so the relay
/// isn't told who is looking; your own groups come from `GroupService`,
/// which is signed in where it has to be. `stop` ends all of it.
@MainActor
final class RelayPageReader: ObservableObject {
    let relayURL: String
    @Published private(set) var groups: [RelayPageGroup] = []
    /// The relay's list is in (or the relay refused it).
    @Published private(set) var listed = false
    /// On air now, checked one by one.
    @Published private(set) var live: [LiveStream] = []
    /// What it runs; nil while that is being found out.
    @Published private(set) var answer: RelayPageAnswer?
    /// Nobody answered at the relay's address.
    @Published private(set) var unreachable = false

    /// Messages shows only the groups: what else the relay runs isn't looked up.
    private let groupsOnly: Bool
    private var book: RelayGroupBook
    private var relayKey = GroupRouting.RelayKey.unknown
    private var socket: RelayPageSocket?
    private var checks: Task<Void, Never>?
    private var liveCheck: Task<Void, Never>?
    private var publishing: Task<Void, Never>?
    private var streams: [LiveStream] = []

    private enum Sub { static let list = "rp-list", voice = "rp-voice", last = "rp-last-", live = "rp-live" }

    init(relayURL: String, groupsOnly: Bool = false) {
        self.groupsOnly = groupsOnly
        self.relayURL = relayURL
        book = RelayGroupBook(relayURL: relayURL)
    }

    func start() {
        guard checks == nil else { return }
        let url = relayURL, onlyGroups = groupsOnly
        checks = Task { [weak self] in
            guard await RelayPageChecks.allows(url), !Task.isCancelled else { self?.unreachable = true; return }
            let store = RelayPageStore.shared
            let kept = store.answer(url)
            var info = kept == nil && !onlyGroups ? nil : store.recentInfo(url)
            if info == nil {
                info = await RelayPageChecks.info(url).info
                guard !Task.isCancelled else { return }
                if let info { store.remember(info, for: url) }
            }
            guard let self else { return }
            guard let info else {
                self.unreachable = true
                self.listed = true
                return
            }
            self.unreachable = false
            self.connect(info)
            if self.groupsOnly { return }
            if let kept { self.show(kept); return }
            let result = await RelayPageChecks.run(url, info: info)
            guard !Task.isCancelled else { return }
            if result.complete { store.keep(result.answer, for: url) }
            self.show(result.answer)
        }
    }

    func stop() {
        checks?.cancel()
        checks = nil
        liveCheck?.cancel()
        liveCheck = nil
        publishing?.cancel()
        publishing = nil
        socket?.close()
        socket = nil
    }

    // MARK: - The socket

    private func connect(_ info: RelayPageInfo) {
        relayKey = info.relayKey.map { .known($0) } ?? .none
        let socket = RelayPageSocket(url: relayURL)
        self.socket = socket
        socket.onFrame = { [weak self, weak socket] frame in
            guard let self, let socket, socket === self.socket else { return }
            self.handle(frame)
        }
        socket.onGivenUp = { [weak self] in self?.listed = true }
        socket.ask(Sub.list, RelayGroupBook.listFilters)
        socket.ask(Sub.voice, RelayGroupBook.voiceFilters)
        socket.open()
    }

    private func show(_ found: RelayPageAnswer) {
        answer = found
        guard found.services.contains(.streaming) else { return }
        // What the Live tab already heard, and what the relay has.
        streams = LiveFeedService.shared.streams
        checkLive()
        socket?.ask(Sub.live, RelayServiceRules.liveFilters)
    }

    private func handle(_ frame: GroupSocket.Frame) {
        switch frame {
        case let .event(event, sub):
            if sub == Sub.live {
                guard event.kind == LiveAnnouncement.kind,
                      let stream = LiveStream(id: event.id, pubkey: event.pubkey, createdAt: Int64(event.createdAt), tags: event.tags)
                else { return }
                streams.append(stream)
                // After the stored ones: a stream that starts or ends while the page is open.
                if liveLoaded { checkLive() }
                return
            }
            book.add(event, relayKey: relayKey)
            publishSoon()
        case let .eose(sub):
            ended(sub)
        case let .answer(.closed(sub, _)):
            ended(sub)
        case .answer: break
        }
    }

    private var liveLoaded = false

    private func ended(_ sub: String) {
        if sub == Sub.live {
            liveLoaded = true
            checkLive()
            return
        }
        guard sub == Sub.list else { return }
        publish()
        listed = true
        for (i, filters) in RelayGroupBook.lastFilters(groups).enumerated() { socket?.ask(Sub.last + String(i), filters) }
    }

    /// A list comes in as a burst: it is drawn a few times a second, not once per event.
    private func publishSoon() {
        guard publishing == nil else { return }
        publishing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.publishing = nil
            self.publish()
        }
    }

    private func publish() {
        let next = book.groups(relayKey: relayKey)
        if next != groups { groups = next }
    }

    // MARK: - Live

    /// An event saying "live" proves nothing: each address is asked.
    private func checkLive() {
        let candidates = RelayServiceRules.liveCandidates(streams, relayURL: relayURL,
                                                          blocked: ConfigService.shared.activeAccountBlockedHexPubkeys)
        liveCheck?.cancel()
        liveCheck = Task { [weak self] in
            var playing: [LiveStream] = []
            for stream in candidates.prefix(10) where await RelayPageChecks.plays(stream) { playing.append(stream) }
            guard let self, !Task.isCancelled else { return }
            if self.live != playing { self.live = playing }
        }
    }
}
