import Foundation

/// The mesh vault copy, v2 (docs/MESH_COPY_V2_CONTRACT.md): B copies A's
/// vault as the backup zip over the mesh, then catches up on every reconnect.
/// The engine does the transfer, restore and relays; the app signs the start,
/// reads the `COPY` lines and shows them. Pure Foundation so MediaLogicTests
/// checks it against the contract's fixtures (docs/fixtures/mesh-copy/).
enum MeshCopyV2 {
    // MARK: Progress lines (contract §3.3, progress-v2-lines.json)

    struct Progress: Equatable {
        var stage: String
        var part: String
        var bytes: (done: Int64, total: Int64)
        var items: (done: Int, total: Int)
        var source: String
        /// "" unless the line names one.
        var error: String

        static func == (a: Progress, b: Progress) -> Bool {
            a.stage == b.stage && a.part == b.part && a.bytes == b.bytes && a.items == b.items
                && a.source == b.source && a.error == b.error
        }

        var isFinished: Bool { stage == "done" || stage == "failed" }

        /// 0...1 for a bar, or nil when the stage has no byte count.
        var fraction: Double? {
            guard bytes.total > 0 else { return nil }
            return min(1, Double(bytes.done) / Double(bytes.total))
        }
    }

    static let stages: Set<String> = ["building", "fetching", "restoring", "relays", "done", "failed"]
    static let parts: Set<String> = ["notes", "media", "-"]
    static let sources: Set<String> = ["mesh", "relays"]
    static let lineMarker = "COPY "

    /// One `COPY` line, anywhere in a log line (a timestamp may lead it).
    /// The first five keys must come in the contract's order; later keys
    /// other than `error` are ignored.
    static func parseLine(_ line: String) -> Progress? {
        // Byte check first: this runs on every relay log line (RelayLogBytes).
        guard RelayLogBytes.contains(line, lineMarker), let r = line.range(of: lineMarker) else { return nil }
        if r.lowerBound != line.startIndex, !line[line.index(before: r.lowerBound)].isWhitespace { return nil }
        let tokens = line[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
        var pairs: [(String, String)] = []
        for t in tokens {
            guard let eq = t.firstIndex(of: "=") else { continue }
            pairs.append((String(t[..<eq]), String(t[t.index(after: eq)...])))
        }
        let order = ["stage", "part", "bytes", "items", "source"]
        guard pairs.count >= order.count, zip(pairs, order).allSatisfy({ $0.0.0 == $0.1 }) else { return nil }
        let v = pairs.prefix(order.count).map(\.1)
        guard stages.contains(v[0]), parts.contains(v[1]), sources.contains(v[4]),
              let bytes = fraction(v[2]), let items = fraction(v[3]) else { return nil }
        let error = pairs.dropFirst(order.count).first(where: { $0.0 == "error" })?.1 ?? ""
        return Progress(stage: v[0], part: v[1], bytes: (bytes.0, bytes.1),
                        items: (Int(items.0), Int(items.1)), source: v[4], error: error)
    }

    private static func fraction(_ s: String) -> (Int64, Int64)? {
        let p = s.split(separator: "/", omittingEmptySubsequences: false)
        guard p.count == 2, let a = Int64(p[0]), let b = Int64(p[1]), a >= 0, b >= 0 else { return nil }
        return (a, b)
    }

    // MARK: Errors (contract §7, errors-v2.json)

    /// What B does for an error code.
    enum Action: String {
        case stop, restart, wait, refetch, relays, `continue`
        case restartNextReconnect = "restart_next_reconnect"
        case resumeNextReconnect = "resume_next_reconnect"
        case keepState = "keep_state"
    }

    struct ErrorInfo: Equatable {
        let code: String
        let action: Action
        /// What the screen says; "" for an error B handles by itself.
        /// `{name}`, `{need}` and `{free}` are filled by `message`.
        let line: String
    }

    static let errors: [ErrorInfo] = [
        .init(code: "auth_refused", action: .stop, line: "Couldn't sign in to {name}"),
        .init(code: "token_refused", action: .restart, line: ""),
        .init(code: "not_owner", action: .stop, line: "{name} belongs to another account"),
        .init(code: "not_found", action: .restart, line: ""),
        .init(code: "busy", action: .restart, line: ""),
        .init(code: "building", action: .wait, line: ""),
        .init(code: "range", action: .refetch, line: ""),
        .init(code: "no_space", action: .relays, line: "{name} is short of space; copying from your relays instead"),
        .init(code: "needs_space", action: .stop, line: "Needs {need} free, this device has {free}"),
        .init(code: "wrong_owner", action: .stop, line: "{name} belongs to another account"),
        .init(code: "unsupported_version", action: .stop, line: "Update this app to copy from {name}"),
        .init(code: "bad_manifest", action: .stop, line: "{name} sent a copy this app can't read"),
        .init(code: "hash_mismatch", action: .restartNextReconnect,
              line: "The copy from {name} arrived damaged; it starts over next time"),
        .init(code: "unreachable", action: .resumeNextReconnect, line: "Waiting for {name}"),
        .init(code: "nothing_restored", action: .stop, line: "Nothing in the copy could be restored"),
        .init(code: "partial", action: .resumeNextReconnect,
              line: "Some of the copy from {name} didn't save; it tries again next time"),
        .init(code: "settings_refused", action: .continue,
              line: "Settings weren't copied: they held something that must stay on {name}"),
        .init(code: "cancelled", action: .keepState, line: "Copy stopped"),
    ]

    static func error(_ code: String) -> ErrorInfo? { errors.first { $0.code == code } }

    /// The plain line for a finished copy's error, or nil when there is none
    /// to show. An unknown code still says something rather than "Done".
    static func message(for progress: Progress, name: String) -> String? {
        guard !progress.error.isEmpty else { return nil }
        let who = displayName(name)
        guard let info = error(progress.error) else { return "The copy from \(who) stopped" }
        guard !info.line.isEmpty else { return nil }
        var text = info.line.replacingOccurrences(of: "{name}", with: who)
        if info.code == "needs_space" {
            // B's engine puts the numbers on that line: bytes=<free>/<need>.
            text = text.replacingOccurrences(of: "{need}", with: gigabytes(progress.bytes.total))
                .replacingOccurrences(of: "{free}", with: gigabytes(progress.bytes.done))
        }
        return text
    }

    static func displayName(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "your other device" : t
    }

    /// "2.4 GB": one decimal under 10 GB, whole above.
    static func gigabytes(_ bytes: Int64) -> String {
        let gb = Double(max(0, bytes)) / 1_000_000_000
        return gb >= 10 ? "\(Int(gb.rounded())) GB" : String(format: "%.1f GB", gb)
    }

    /// The screen's line for a running stage.
    static func stageLine(_ p: Progress, name: String) -> String {
        let who = displayName(name)
        switch p.stage {
        case "building": return "\(who) is getting your vault ready…"
        case "fetching": return p.part == "media" ? "Copying your photos and videos from \(who)…" : "Copying your notes from \(who)…"
        case "restoring": return p.part == "media" ? "Saving your photos and videos…" : "Saving your notes…"
        case "relays": return "Getting anything else from your relays…"
        case "failed": return message(for: p, name: name) ?? "The copy from \(who) stopped"
        default: return "Copied from \(who)"
        }
    }

    // MARK: Start (contract §2)

    /// The NIP-98 `u` for the start: scheme, host and port of the mesh base
    /// with the fixed path. The base's own path (its ingress token) is never
    /// signed: A checks only the path, and the token must not leave B.
    static func startURL(base: URL) -> String? {
        guard let scheme = base.scheme, let host = base.host, !host.isEmpty else { return nil }
        let port = base.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/copy/v2/start"
    }

    /// StartCopyFromC / CopySyncC: 0 started, 2 busy, 3 relay not running.
    enum StartResult: Equatable {
        case started, busy, relayNotRunning, failed(Int32)
        init(code: Int32) {
            switch code {
            case 0: self = .started
            case 2: self = .busy
            case 3: self = .relayNotRunning
            default: self = .failed(code)
            }
        }

        /// A copy is running (this one, or one already under way).
        var isRunning: Bool { self == .started || self == .busy }
    }

    /// Why a start or catch-up did not happen, for the logs (diagnosis
    /// only: the paths were silent before, Logen 2026-11-05). Peers are
    /// shown by their first characters; never the base (it holds the token).
    enum NotStarted: Equatable {
        /// A copy with this device is already running or being started.
        case alreadyRunning
        /// A catch-up wanted while another copy (or its start) is on.
        case busyWithAnother
        /// This device's mesh gave no loopback base to the peer (mesh off,
        /// engine not running, or the peer never connected) for the whole wait.
        case noMeshLink(seconds: Int)
        /// The owner's signer did not sign the start (kind 27235).
        case notSigned(String)

        func line(peer: String) -> String {
            let who = String(peer.prefix(12))
            switch self {
            case .alreadyRunning:
                return "Mesh copy: not started with \(who)…: a copy with it is already running"
            case .busyWithAnother:
                return "Mesh copy: catch-up with \(who)… skipped: another copy is running"
            case .noMeshLink(let seconds):
                return "Mesh copy: not started with \(who)…: no mesh link to it (no ingress) in \(seconds) s"
            case .notSigned(let why):
                return "Mesh copy: not started with \(who)…: the start was not signed (\(why))"
            }
        }
    }

    // MARK: Settings restarts wait for a copy

    /// How often a held settings restart looks again while a copy is on.
    static let restartHoldPoll: TimeInterval = 2

    /// Seconds a relay settings restart still waits, given the quiet-period
    /// and minimum-gap waits left. A restart cuts a running copy: on
    /// 2026-11-06 a fresh iPad adopted its owner's relay list mid copy, the
    /// restart cancelled the copy, and the phone finished packing it 3 s
    /// later. So while a copy or catch-up is starting or running the restart
    /// keeps waiting, and runs (with the latest settings) once it ends, as
    /// it already does for an import.
    static func settingsRestartWait(quietLeft: TimeInterval, gapLeft: TimeInterval,
                                    copyActive: Bool) -> TimeInterval {
        let wait = max(quietLeft, gapLeft)
        return copyActive ? max(wait, restartHoldPoll) : wait
    }

    // MARK: B's own record: what to resume and whom to catch up with

    /// How long a start keeps trying while B's relay comes up (code 3).
    static let relayWaitWindow = 90
    static let retryEvery = 3
    /// A catch-up with one linked device at most this often.
    static let syncEvery = 15 * 60

    /// How often the open app looks for a device that is due. Short, so a
    /// sync comes `syncEvery` after the last one ended, not a round later;
    /// a look with nothing due only compares dates.
    static let lookEvery = 60

    /// A copy the other device can't be reached for (`unreachable`, after the
    /// engine's own ~20 s) is tried again this often, for `unreachableRetryFor`
    /// from the first miss; then it has failed and waits for Try again (Logen,
    /// 2026-11-06). Before, it sat on "Waiting" until a reconnect.
    static let unreachableRetryEvery = 15
    static let unreachableRetryFor = 5 * 60

    /// The other device's own answer in a running line: from `fetching` on,
    /// B holds its token and part of the copy. `building` is too early: a
    /// build that fails there needs a new start, and the engine uses a kept
    /// one only when it has to.
    static func isAnswer(_ p: Progress) -> Bool { ["fetching", "restoring", "relays"].contains(p.stage) }

    /// Seconds until a first copy that stopped with `error` starts again on
    /// its own, after `tries` such stops in a row: 15 s, 1 min, 4 min, then
    /// every `syncEvery`. Nil when it doesn't: the person stopped it, it is
    /// `unreachable` (`Retry` has that), or it is one B gives up on.
    static func againAfter(_ error: String, tries: Int) -> Int? {
        switch MeshCopyV2.error(error)?.action {
        case .restart?, .wait?:
            return tries >= 3 ? syncEvery : unreachableRetryEvery << (2 * max(0, tries))
        case .restartNextReconnect?: return syncEvery
        case .resumeNextReconnect?: return error == "unreachable" ? nil : syncEvery
        default: return nil
        }
    }

    /// What B does next about a copy it can't reach.
    enum Retry: Equatable {
        /// Nothing to retry: no copy pending, or it isn't unreachable.
        case none
        /// Try again in this many seconds.
        case after(Int)
        /// Tried for `unreachableRetryFor`: failed, Try again starts over.
        case gaveUp
    }

    /// The copy screen's line while B keeps trying, and once it has failed.
    static func unreachableLine(_ r: Retry, name: String) -> String? {
        let who = displayName(name)
        switch r {
        case .none: return nil
        case .after: return "Can't reach \(who) yet. Trying again…"
        case .gaveUp: return "Couldn't reach \(who). Make sure it's on and Nostr Vault is open, then try again."
        }
    }

    /// Kept in UserDefaults on B. No token, no address: the engine keeps the
    /// token, and the base is dialled fresh each time.
    struct Record: Codable, Equatable {
        /// The copy under way or cut short: its peer, name, and whether the
        /// next try needs a fresh signed start (the engine dropped its state).
        struct Pending: Codable, Equatable {
            var peer: String
            var name: String
            var freshStart: Bool
        }
        var pending: Pending?
        /// Peers copied from, with the last catch-up time.
        var copied: [String: Int] = [:]
        /// When the pending copy first couldn't reach its device (nil while it
        /// can, or no copy is pending). Older saves decode it as nil.
        var unreachableSince: Int?
        /// Per peer, the last copy or catch-up that ended `done` and whose
        /// start this app saw: when it started and when it ended. Unlike
        /// `copied`, a failed run or `adopt` never stamps it, so the Cashu
        /// new-wallet gate (G1) can ask "did a catch-up asked for after X end
        /// well?". Older saves decode it as nil.
        var caughtUp: [String: CaughtUp]?
        /// Catch-ups started and not ended: the link was lost or the app
        /// closed. Older saves decode it as nil.
        var unfinished: [String]?

        struct CaughtUp: Codable, Equatable {
            var from: Int
            var at: Int
        }

        /// A finished `COPY` line from `peer`, applied to the record.
        /// `startedAt`: when this app started that run (nil when it didn't
        /// see the start, such as a copy resumed from an earlier launch).
        mutating func finished(_ p: Progress, peer: String, now: Int, startedAt: Int? = nil) {
            guard p.isFinished else { return }
            if p.stage == "done", let startedAt {
                var done = caughtUp ?? [:]
                done[peer] = CaughtUp(from: startedAt, at: now)
                caughtUp = done
            }
            // A catch-up's line (the engine prints one since #2480) leaves
            // another device's pending first copy alone. A catch-up that
            // fails for good is stamped too, so it waits `syncEvery` instead
            // of running at every open; a cut one (unreachable, cancelled)
            // stays due.
            if pending?.peer != peer {
                if p.stage == "done" || (copied[peer] != nil && !Self.cutShort.contains(p.error)) {
                    copied[peer] = now
                    ended(peer)
                }
                return
            }
            if p.stage == "done" {
                pending = nil
                unreachableSince = nil
                copied[peer] = now
                return
            }
            if p.error == "unreachable", pending?.peer == peer {
                unreachableSince = unreachableSince ?? now
            } else {
                unreachableSince = nil
            }
            switch MeshCopyV2.error(p.error)?.action {
            case .resumeNextReconnect?, .keepState?, .wait?:
                // `freshStart` stays as it is: only the other device's answer
                // ends the need for a signed start (`answered`).
                break
            case .restartNextReconnect?, .restart?:
                pending?.freshStart = true
            default:
                // A stop (another owner, no space, an old app) or relays: no retry.
                pending = nil
            }
        }

        /// A running line from `peer`: once it is that device's answer, B
        /// resumes with the token it holds, with no new signed start.
        mutating func answered(_ p: Progress, peer: String) {
            guard pending?.peer == peer, MeshCopyV2.isAnswer(p) else { return }
            pending?.freshStart = false
        }

        /// A catch-up with `peer` is starting: due until it ends, also when
        /// the app is closed in the middle of it.
        mutating func catchingUp(_ peer: String) {
            guard copied[peer] != nil, unfinished?.contains(peer) != true else { return }
            unfinished = (unfinished ?? []) + [peer]
        }

        private mutating func ended(_ peer: String) {
            guard let left = unfinished?.filter({ $0 != peer }) else { return }
            unfinished = left.isEmpty ? nil : left
        }

        /// A catch-up stopped by a lost link or a stop: due again at once.
        static let cutShort: Set<String> = ["unreachable", "cancelled"]

        /// A device taken out of My Devices: no resume, no catch-up with it.
        mutating func forget(_ peer: String) {
            if pending?.peer == peer {
                pending = nil
                unreachableSince = nil
            }
            copied[peer] = nil
            caughtUp?[peer] = nil
            ended(peer)
        }

        /// A try that never reached the engine (no mesh link to the device):
        /// counts as a miss like the engine's `unreachable` line.
        mutating func missed(peer: String, now: Int) {
            guard pending?.peer == peer else { return }
            unreachableSince = unreachableSince ?? now
        }

        /// Try again, the device came back, or a new start: a fresh window.
        mutating func retryNow() { unreachableSince = nil }

        /// What to do about the pending copy now (see `Retry`).
        func retry(now: Int) -> Retry {
            guard pending != nil, let since = unreachableSince else { return .none }
            return now - since >= MeshCopyV2.unreachableRetryFor ? .gaveUp : .after(MeshCopyV2.unreachableRetryEvery)
        }

        /// Devices the engine copied from (CopyHeldPeersC) that this record
        /// lost: a first copy whose done line the app could not read (before
        /// 2026-11-23) never landed in `copied`, so the device was never
        /// caught up with. They come back due now.
        mutating func adopt(_ held: [String]) {
            for peer in held where copied[peer] == nil && pending?.peer != peer {
                copied[peer] = 0
            }
        }

        /// Devices whose first copy stopped on a refused token
        /// (CopyRefusedPeersC) with nothing pending: the first one starts
        /// again, signed by this device's mesh key, so its rank comes over.
        /// `names` gives each device's name from My Devices, so a failure
        /// line reads "Couldn't sign in to Studio Mac", not "to ".
        mutating func restartRefused(_ refused: [String], names: [String: String] = [:]) {
            guard pending == nil, let peer = refused.first(where: { copied[$0] == nil }) else { return }
            pending = .init(peer: peer, name: names[peer] ?? "", freshStart: true)
        }

        /// `syncDue` while the app stays open: one that is away is tried once
        /// per `syncEvery` (`tried`: when it last was), not at every look.
        func lookDue(now: Int, tried: [String: Int]) -> [String] {
            syncDue(now: now).filter { now - (tried[$0] ?? 0) >= MeshCopyV2.syncEvery }
        }

        /// The linked devices due a catch-up now: copied before, not the one
        /// a copy is still pending with, and not in the last `syncEvery`
        /// unless the last one was cut short.
        func syncDue(now: Int) -> [String] {
            copied.filter { peer, last in
                peer != pending?.peer && (now - last >= MeshCopyV2.syncEvery || unfinished?.contains(peer) == true)
            }
                .keys.sorted()
        }
    }
}
