import Foundation

/// What a group relay's page shows (`GroupRelayView`): its info page
/// (NIP-11), and the groups it lists. What it runs is `RelayServices`.
/// Pure, so `MediaLogicTests` compiles it.

/// The parts of a relay's NIP-11 document the page uses.
struct RelayPageInfo: Codable, Equatable {
    var name = ""
    var about = ""
    var icon = ""
    var banner = ""
    /// Signs the relay's groups (`GroupRouting.relayKey`).
    var relayKey: String?
    /// The document's `self`: a special feed of this relay has the same one.
    var selfKey: String?
    var nips: [Int] = []
    /// Lists at least one GRASP: it keeps git projects.
    var hostsCode = false
    /// Runs Pyramid, the one relay whose other services can be looked up.
    var isPyramid = false

    static let pyramid = "https://github.com/fiatjaf/pyramid"

    var iconURL: URL? { Self.https(icon) }
    var bannerURL: URL? { Self.https(banner) }

    init() {}

    /// nil when `data` isn't a JSON object.
    init?(document data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func text(_ key: String) -> String {
            (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        name = GroupInfo.cleanName(text("name"))
        about = String(text("description").prefix(2000))
        icon = text("icon")
        banner = text("banner")
        if case .known(let key) = GroupRouting.relayKey(fromInfo: data) { relayKey = key }
        let own = text("self").lowercased()
        selfKey = GroupWireEvent.isHex64(own) ? own : nil
        nips = (obj["supported_nips"] as? [Any] ?? []).compactMap {
            ($0 as? NSNumber)?.intValue ?? ($0 as? String).flatMap { Int($0) }
        }
        hostsCode = (obj["supported_grasps"] as? [Any])?.isEmpty == false
        isPyramid = text("software") == Self.pyramid
    }

    private static func https(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}

/// One of the account's group relays, for "Your group relays".
struct GroupRelay: Identifiable, Equatable {
    let url: String
    /// How many of its groups the account is in.
    let joined: Int

    var id: String { url }
    var host: String { GroupRef(relayURL: url, groupId: "").host }

    /// Each relay of `refs` once, in their order.
    static func list(_ refs: [GroupRef]) -> [GroupRelay] {
        var order: [String] = []
        var count: [String: Int] = [:]
        for ref in refs {
            if count[ref.relayURL] == nil { order.append(ref.relayURL) }
            count[ref.relayURL, default: 0] += 1
        }
        return order.map { GroupRelay(url: $0, joined: count[$0] ?? 0) }
    }

    var line: String { joined == 1 ? "You're in 1 of its groups" : "You're in \(joined) of its groups" }
}

/// A group in the relay's own list.
struct RelayPageGroup: Identifiable, Equatable {
    let ref: GroupRef
    var info: GroupInfo
    /// nil until its 39002 came in, or when the relay hides it.
    var members: Int?
    var voice: [String]?
    /// created_at of its newest message; only ever read for an open group.
    var lastAt: Int?

    var id: GroupRef { ref }

    /// Anyone can read it and join it: the only groups whose chat is asked for its last message.
    static func isOpen(_ info: GroupInfo) -> Bool { !info.isClosed && !info.isPrivate }
}

/// The groups a relay lists, from its 39000, 39002 and 39004 and, for the
/// open ones, their newest message.
struct RelayGroupBook: Equatable {
    private struct Newest: Equatable { var at = 0; var event: GroupWireEvent? }

    private let relayURL: String
    private var metadata: [String: Newest] = [:]
    private var members: [String: Newest] = [:]
    private var voice: [String: Newest] = [:]
    private var last: [String: Int] = [:]
    /// Groups of one relay shown at most.
    static let cap = 200

    init(relayURL: String) { self.relayURL = relayURL }

    /// Takes one event in. The relay's own lists count only with the
    /// relay's signature (`GroupRouting.verdict`).
    mutating func add(_ event: GroupWireEvent, relayKey: GroupRouting.RelayKey) {
        if event.kind == GroupKinds.chat {
            guard let id = event.firstTagValue("h"), let group = metadata[id]?.event.flatMap({ info($0, id) }),
                  RelayPageGroup.isOpen(group) else { return }
            last[id] = max(last[id] ?? 0, event.createdAt)
            return
        }
        guard GroupRouting.isRelayState(event.kind), GroupRouting.verdict(for: event, relayKey: relayKey) == .accept,
              let id = event.firstTagValue("d"), GroupRef.isValidId(id) else { return }
        func keep(_ book: inout [String: Newest]) {
            guard event.createdAt >= book[id]?.at ?? 0, book[id] != nil || book.count < Self.cap else { return }
            book[id] = Newest(at: event.createdAt, event: event)
        }
        switch event.kind {
        case GroupKinds.metadata: keep(&metadata)
        case GroupKinds.members: keep(&members)
        case GroupKinds.livekitParticipants: keep(&voice)
        default: break
        }
    }

    private func info(_ event: GroupWireEvent, _ id: String) -> GroupInfo? {
        GroupInfo(event: event, ref: GroupRef(relayURL: relayURL, groupId: id))
    }

    /// The groups to list. One marked `hidden` isn't for listing: Pyramid
    /// leaves a deleted group behind that way too.
    func groups(relayKey: GroupRouting.RelayKey) -> [RelayPageGroup] {
        metadata.compactMap { id, newest in
            guard let event = newest.event, !event.tags.contains(where: { $0.first == "hidden" }),
                  let info = info(event, id) else { return nil }
            let ref = info.ref
            return RelayPageGroup(
                ref: ref, info: info,
                members: members[id]?.event.flatMap { GroupMember.list(from: $0, ref: ref)?.count },
                voice: voice[id]?.event.flatMap { GroupVoice.participants(from: $0, ref: ref, relayKey: relayKey) },
                lastAt: RelayPageGroup.isOpen(info) ? last[id] : nil)
        }
        .sorted(by: Self.isBefore)
    }

    /// The most recently active first, then by name; the id settles a tie,
    /// so the order never jumps between two draws.
    static func isBefore(_ a: RelayPageGroup, _ b: RelayPageGroup) -> Bool {
        if (a.lastAt ?? 0) != (b.lastAt ?? 0) { return (a.lastAt ?? 0) > (b.lastAt ?? 0) }
        let order = a.info.name.localizedCaseInsensitiveCompare(b.info.name)
        return order == .orderedSame ? a.ref.groupId < b.ref.groupId : order == .orderedAscending
    }

    // MARK: - What is asked

    /// Every group the relay lists, and its members.
    static let listFilters: [[String: Any]] = [["kinds": [GroupKinds.metadata], "limit": 500],
                                               ["kinds": [GroupKinds.members], "limit": 500]]
    /// Who is in voice, in a REQ of its own (`GroupFrames.voiceParticipantsFilter`).
    static let voiceFilters: [[String: Any]] = [["kinds": [GroupKinds.livekitParticipants], "limit": 500]]

    /// The newest message of each open group in `groups`, ten to a REQ.
    static func lastFilters(_ groups: [RelayPageGroup]) -> [[[String: Any]]] {
        let filters = groups.filter { RelayPageGroup.isOpen($0.info) }
            .map { GroupFrames.contentFilter($0.ref, limit: 1) }
        return stride(from: 0, to: filters.count, by: 10).map { Array(filters[$0..<min($0 + 10, filters.count)]) }
    }
}
