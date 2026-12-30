import Foundation

/// What a river card's buttons do, and the words and rules for putting a
/// relay in your lists or taking it out. Words: PLANS/NV_WOR_ACTIONS_2026_12_30.md
/// §4, the same on Android. Saving is My Relays' own (`RelayListSaver`).
/// Pure, so `MediaLogicTests` checks it.
enum RiverAction: Equatable, CaseIterable {
    case messages, feed, edit, add, remove

    var title: String {
        switch self {
        case .messages: return "Open in Messages"
        case .feed: return "Relay feed"
        case .edit: return "Edit"
        case .add: return "Add"
        case .remove: return "Remove"
        }
    }

    var hint: String {
        switch self {
        case .messages: return "Shows this relay's groups"
        case .feed: return "Shows this relay's posts in Feed"
        case .edit: return "Opens My Relays"
        case .add: return "Puts it in your relay lists"
        case .remove: return "Takes it out of your relay lists. Asks first"
        }
    }

    static let yours: [RiverAction] = [.feed, .edit, .remove]
    static let theirs: [RiverAction] = [.feed, .add]
    static let group: [RiverAction] = [.messages, .feed]
}

/// The relay a card's button is for.
struct RiverSpot: Equatable {
    let url: String
    let name: String
    /// People you follow post there: it can stay on the river once removed.
    var followed = false
}

enum RiverEdits {
    typealias State = RelayDraft.State
    typealias Job = RelayMatrix.Job

    /// The three lists a relay can be in. Look-ups and imports are My Relays › Advanced.
    static let jobs: [Job] = [.read, .write, .dms]

    enum Words {
        static let add = "Add a relay"
        static let placeholder = "relay.example.com"
        static let footer = "Add publishes your lists, so other Nostr apps see it too."
        static let notAnAddress = "That isn't a relay address. It looks like relay.example.com."
        static let privateAddress = "This address only works on your own network, so other people can't reach it."
        static func already(_ name: String) -> String { "\(name) is already in your lists. Tap it on the river, then Edit, to change it." }
        static func blocked(_ name: String) -> String { "You blocked \(name). Unblock it in My Relays › Advanced first." }
        static let ownVault = "That's your own Vault. It already keeps a copy of everything."
        static let noneOn = "Turn on at least one."
        static func added(_ name: String) -> String { "\(name) added" }

        static func remove(_ name: String) -> String { "Remove \(name)?" }
        static let mayStay = "Posts there from people you follow may still show up."
        static let onlyPosts = "It's your only relay for posts. Add another one first, or nobody can read what you post."
        static let onlyRead = "It's your only relay for reading. Add another one first, or replies and mentions won't reach you."
        static let onlyMessages = "It's your only relay for messages. Add another one first, or nobody can send you private messages."
        static func notListed(_ name: String) -> String {
            "\(name) isn't in your lists, so there's nothing to remove. Nostr Vault uses it until you pick your own relays."
        }
        static func removed(_ name: String) -> String { "\(name) removed" }

        static let checking = "Checking your relays…"
        static let unchecked = "Your relays couldn't be checked just now, so nothing was changed."
        static let checkAgain = "Check again"
        static let saving = "Saving…"
        static let noFeed = "This relay's feed can't be opened here."

        static func title(_ job: Job) -> String { job == .read ? "Read" : job == .write ? "Post" : "Messages" }
        static func detail(_ job: Job) -> String {
            switch job {
            case .read: return "Replies and mentions reach you here"
            case .write: return "People who follow you read your posts here"
            default: return "Private messages to you are sent here"
            }
        }
    }

    /// Both lists were looked up and settled: only then may a card save.
    static func settled(_ published: RelayDraft.Published) -> Bool {
        published.hasAccount && (published.relayListKnown || published.relayListNoneFound)
            && (published.dmListKnown || published.dmListNoneFound)
    }

    // MARK: Add

    enum Typed: Equatable { case relay(String), refused(String) }

    /// The address as it will be listed, or why it can't be.
    static func typed(_ text: String, in state: State, pinned: [String], blocked: [String]) -> Typed {
        guard let url = RelayMatrix.relayURL(from: text), let host = URL(string: url)?.host,
              host.contains(".") || host.contains(":") || host.lowercased() == "localhost" else { return .refused(Words.notAnAddress) }
        let key = RelayMatrix.key(url), name = RelayMatrix.label(key)
        if pinned.contains(where: { !$0.isEmpty && RelayMatrix.key($0) == key }) { return .refused(Words.ownVault) }
        if RelayBlocklist.isBlocked(url, in: blocked) { return .refused(Words.blocked(name)) }
        guard RelayDraft.listable(url) else { return .refused(Words.privateAddress) }
        return jobsOf(key, in: state).isEmpty ? .relay(url) : .refused(Words.already(name))
    }

    static func adding(_ url: String, jobs: Set<Job>, to state: State) -> State {
        RelayDraft.add(state, url: url, jobs: jobs)
    }

    // MARK: Remove

    enum Removal: Equatable { case ask(String), refused(String) }

    /// What the question says, or why there is none. My Relays never saves a
    /// list with nothing in it, so neither does this: the same rule decides.
    static func removal(of spot: RiverSpot, from state: State, ownRelay: String, ownInboxes: [String]) -> Removal {
        let key = RelayMatrix.key(spot.url), has = jobsOf(key, in: state)
        guard !has.isEmpty else { return .refused(Words.notListed(spot.name)) }
        if let problem = RelaysPageLogic.saveProblem(removing(spot.url, from: state), ownRelay: ownRelay, ownInboxes: ownInboxes) {
            let yours = RelayDraft.yoursLists(state)
            let only: [(Job, RelayMatrix.Problem, String)] = [(.write, .noWrite, Words.onlyPosts), (.read, .noRead, Words.onlyRead),
                                                              (.dms, .noDMs, Words.onlyMessages)]
            let why = only.first { job, kind, _ in kind.title == problem && yours[job].map(RelayMatrix.key) == [key] }
            return .refused(why?.2 ?? problem)
        }
        return .ask([stops(has, spot.name), spot.followed ? Words.mayStay : nil].compactMap { $0 }.joined(separator: " "))
    }

    /// Out of the three lists; a look-up or import it also does stays.
    static func removing(_ url: String, from state: State) -> State {
        RelayDraft.setJobs(state, url: url, jobs: Set(jobs), on: false)
    }

    /// "You'll stop reading from, posting to and getting messages on nos.lol."
    static func stops(_ has: Set<Job>, _ name: String) -> String {
        let parts = jobs.filter(has.contains).map { $0 == .read ? "reading from" : $0 == .write ? "posting to" : "getting messages on" }
        let list = parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        return "You'll stop \(list) \(name)."
    }

    private static func jobsOf(_ key: String, in state: State) -> Set<Job> {
        RelayDraft.jobs(state.draft, key).intersection(jobs)
    }
}
