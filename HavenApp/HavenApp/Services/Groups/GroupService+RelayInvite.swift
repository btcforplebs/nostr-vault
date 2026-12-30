import Foundation

/// What the relay invite steps are waiting for (`GroupService+RelayInvite`).
struct GroupRelayInviteState {
    /// Each relay's NIP-11 answer about invites, by relay URL.
    var support: [String: RelayMembership.Support] = [:]
    var supportTasks: [String: Task<RelayMembership.Support, Never>] = [:]
    /// The member-list REQ of each relay, and how many screens watch it.
    var memberSubs: [String: String] = [:]
    var watchers: [String: Int] = [:]
    /// created_at of each relay's 13534 shown: an older one never replaces it.
    var membersAt: [String: Int] = [:]
    /// Mint REQs waiting for their 28935, by sub id.
    var mints: [String: (relay: String, continuation: CheckedContinuation<Result<RelayMembership.Invite, RelayMembership.MintFailure>, Never>)] = [:]
    /// Claims (28934) waiting for their OK, by event id.
    var claims: [String: (relay: String, frame: String, continuation: CheckedContinuation<RelayMembership.ClaimResult, Never>)] = [:]
}

/// Relay membership for groups on a NIP-43 relay (pyramid), Apple column of
/// RESEARCH/NV_RELAY_INVITE_FLOW_2026_12_15.md §3:
///
/// - (a) who in the group isn't in the relay yet ("Not fully joined"), and
///   letting them in with NIP-86 `allowpubkey` ("Join Group");
/// - (b) "Invite a friend": one 28935 REQ per tap, never on render;
/// - (c) a link's `rc`: claimed (28934) before the group join, "duplicate:"
///   counting as success.
///
/// Everything runs on the group's own socket, as the active account; the
/// rules are `RelayMembership`. Android twin: service/groups/GroupRelayInvite.kt.
extension GroupService {
    static let relayInviteDeadline: TimeInterval = 15

    // MARK: - Support (NIP-11)

    /// Whether `ref`'s relay does NIP-43, and its key; asked once per relay per run.
    func relayInviteSupport(_ ref: GroupRef) async -> RelayMembership.Support {
        let url = ref.relayURL
        if let known = relayInvite.support[url] { return known }
        guard !RelayBlocklist.isBlocked(url) else { return .none }
        if let task = relayInvite.supportTasks[url] { return await task.value }
        let gen = generation
        let task = Task { @MainActor () -> RelayMembership.Support in
            guard let ws = URL(string: url), let info = RelayInfoDocument.url(forRelay: ws) else { return .none }
            var req = URLRequest(url: info, timeoutInterval: 8)
            req.setValue("application/nostr+json", forHTTPHeaderField: "Accept")
            guard let (data, http) = await CappedBody.fetch(req, seconds: 8), (200..<300).contains(http.statusCode) else {
                return .none
            }
            return RelayMembership.support(fromInfo: data)
        }
        relayInvite.supportTasks[url] = task
        let support = await task.value
        guard gen == generation else { return .none }
        relayInvite.supportTasks[url] = nil
        relayInvite.support[url] = support
        return support
    }

    // MARK: - (a) Member list

    /// A screen shows `ref`'s relay members: read its 13534 and live 8000/8001.
    func watchRelayMembers(_ ref: GroupRef) {
        let url = ref.relayURL
        relayInvite.watchers[url, default: 0] += 1
        guard relayInvite.memberSubs[url] == nil else { return }
        let gen = generation
        Task { @MainActor in
            let support = await relayInviteSupport(ref)
            guard gen == generation, support.invites, support.relayKey != nil,
                  (relayInvite.watchers[url] ?? 0) > 0, relayInvite.memberSubs[url] == nil else { return }
            let id = subId("rm")
            relayInvite.memberSubs[url] = id
            socket(for: url).subscribe(id, filters: RelayMembership.membersFilters(since: Int(Date().timeIntervalSince1970) - 60))
        }
    }

    func endRelayMembers(_ ref: GroupRef) {
        let url = ref.relayURL
        guard let count = relayInvite.watchers[url] else { return }
        guard count <= 1 else { relayInvite.watchers[url] = count - 1; return }
        relayInvite.watchers[url] = nil
        if let id = relayInvite.memberSubs.removeValue(forKey: url) { sockets[url]?.unsubscribe(id) }
    }

    /// Whether the account is in `ref`'s relay; nil until its list came in.
    func isRelayMember(_ ref: GroupRef) -> Bool? {
        relayMembers[ref.relayURL].map { $0.contains(account) }
    }

    /// Group members (39002) not in the relay yet; nil when there's nothing to compare.
    func notFullyJoined(_ ref: GroupRef) -> [String]? {
        guard let relay = relayMembers[ref.relayURL], let members = states[ref]?.members else { return nil }
        return RelayMembership.notFullyJoined(groupMembers: members.map(\.pubkey), relayMembers: relay)
    }

    // MARK: - (a) Join Group (NIP-86 allowpubkey)

    /// Lets `pubkey` into `ref`'s relay. Uses one of the account's invites.
    func addToRelay(_ pubkey: String, ref: GroupRef) async -> RelayMembership.AddResult {
        guard canSign else { return .failed(Self.readOnly) }
        let me = account, gen = generation
        guard let url = RelayMembership.managementURL(relayURL: ref.relayURL),
              let body = RelayMembership.allowBody(pubkey: pubkey, reason: "group \(ref.groupId)") else {
            return .failed("Couldn't reach the group.")
        }
        guard let signed = await NostrService.shared.signEventAsync(kind: RelayMembership.httpAuthKind, content: "",
                                                                    tags: RelayMembership.httpAuthTags(url: url, body: body)),
              gen == generation, signed.pubkey == me, ConfigService.shared.activeAccountHexPubkey == me else {
            return .failed(gen == generation ? Self.notSigned : Self.accountChanged)
        }
        let dict: [String: Any] = ["id": signed.id, "pubkey": signed.pubkey, "created_at": signed.created_at,
                                   "kind": signed.kind, "tags": signed.tags, "content": signed.content, "sig": signed.sig]
        guard NostrEventVerifier.isValid(dict), let json = try? JSONSerialization.data(withJSONObject: dict) else {
            return .failed(Self.notSigned)
        }
        var req = URLRequest(url: url, timeoutInterval: Self.relayInviteDeadline)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue(RelayMembership.contentType, forHTTPHeaderField: "Content-Type")
        req.setValue("Nostr " + json.base64EncodedString(), forHTTPHeaderField: "Authorization")
        guard let (data, http) = await CappedBody.fetch(req, seconds: Self.relayInviteDeadline) else {
            return .failed("Couldn't reach the group.")
        }
        let result = RelayMembership.addResult(status: http.statusCode, body: data)
        // Shown at once; the relay's 8000 and new 13534 follow.
        if result == .added, gen == generation { relayMembers[ref.relayURL]?.insert(pubkey.lowercased()) }
        return result
    }

    // MARK: - (b) Invite a friend (28935)

    /// Asks the relay for one new invite code. One call per tap: each REQ mints a code.
    func mintRelayInvite(_ ref: GroupRef) async -> Result<RelayMembership.Invite, RelayMembership.MintFailure> {
        guard canSign else { return .failure(.other(Self.readOnly)) }
        let gen = generation, url = ref.relayURL
        let support = await relayInviteSupport(ref)
        guard gen == generation else { return .failure(.other(Self.accountChanged)) }
        guard support.invites, support.relayKey != nil else { return .failure(.other("This group can't make invites.")) }
        let id = subId("ri")
        let socket = socket(for: url)
        let result = await withCheckedContinuation { continuation in
            relayInvite.mints[id] = (url, continuation)
            socket.requestOnce(id, filters: [RelayMembership.inviteFilter()])
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.relayInviteDeadline * 1_000_000_000))
                guard let self, gen == self.generation else { return }
                self.finishMint(id, .failure(.other("The group didn't answer. Try again.")))
            }
        }
        return result
    }

    private func finishMint(_ id: String, _ result: Result<RelayMembership.Invite, RelayMembership.MintFailure>) {
        guard let pending = relayInvite.mints.removeValue(forKey: id) else { return }
        sockets[pending.relay]?.endRequest(id)
        pending.continuation.resume(returning: result)
    }

    // MARK: - (c) Claim a link's `rc` (28934)

    /// Claims `code` on `ref`'s relay. Sent after the Join tap only.
    func claimRelayInvite(_ ref: GroupRef, code: String) async -> RelayMembership.ClaimResult {
        guard canSign else { return .failed(Self.readOnly) }
        let gen = generation, url = ref.relayURL
        // The relay may ask us to sign in: allowed for the join in progress.
        joiningRelays[url, default: 0] += 1
        updateRelayKeys()
        defer {
            if gen == generation {
                joiningRelays[url, default: 1] -= 1
                if joiningRelays[url] == 0 { joiningRelays[url] = nil }
                updateRelayKeys()
            }
        }
        guard let (event, frame) = await sign(kind: RelayMembership.claimKind, content: "",
                                              tags: RelayMembership.claimTags(code)),
              gen == generation else {
            return .failed(gen == generation ? Self.notSigned : Self.accountChanged)
        }
        let socket = socket(for: url)
        return await withCheckedContinuation { continuation in
            relayInvite.claims[event.id] = (url, frame, continuation)
            guard socket.publish(frame) else {
                finishClaim(event.id, .failed("Couldn't reach the group."))
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.relayInviteDeadline * 1_000_000_000))
                guard let self, gen == self.generation else { return }
                self.finishClaim(event.id, .failed("The group didn't answer the invite."))
            }
        }
    }

    /// The Join tap's first step for a link with `rc`: nil when claimed
    /// (or already in), else the reason, with the group join still offered.
    func claimRelayInviteForJoin(_ ref: GroupRef, code: String) async -> String? {
        guard case .failed(let why) = await claimRelayInvite(ref, code: code) else { return nil }
        return why + " " + Self.stillJoin
    }

    static let stillJoin = "You can still join the group."

    private func finishClaim(_ id: String, _ result: RelayMembership.ClaimResult) {
        guard let pending = relayInvite.claims.removeValue(forKey: id) else { return }
        if case .failed = result { sockets[pending.relay]?.withdraw(pending.frame, id: id) }
        pending.continuation.resume(returning: result)
    }

    // MARK: - Frames

    /// The frames that belong to the relay invite steps; true when handled.
    func handleRelayInvite(_ frame: GroupSocket.Frame, from socket: GroupSocket) -> Bool {
        let url = socket.url
        switch frame {
        case let .event(event, sub):
            if relayInvite.memberSubs[url] == sub {
                receiveRelayMembers(event, relay: url)
                return true
            }
            guard let pending = relayInvite.mints[sub], pending.relay == url else { return false }
            if let key = relayInvite.support[url]?.relayKey,
               let invite = RelayMembership.invite(from: event, relayKey: key, account: account) {
                finishMint(sub, .success(invite))
            }
            return true
        case let .eose(sub):
            if relayInvite.memberSubs[url] == sub { return true }
            guard let pending = relayInvite.mints[sub], pending.relay == url else { return false }
            finishMint(sub, .failure(.other("The group didn't make an invite. Try again.")))
            return true
        case let .answer(.closed(sub, message)):
            if relayInvite.memberSubs[url] == sub { return true }
            guard let pending = relayInvite.mints[sub], pending.relay == url else { return false }
            if GroupFrames.isAuthRequired(message), socket.awaitsAuthRetry(sub) { return true }
            finishMint(sub, .failure(RelayMembership.mintFailure(message)))
            return true
        case let .answer(.ok(id, accepted, message)):
            guard let pending = relayInvite.claims[id], pending.relay == url else { return false }
            if !accepted, GroupFrames.isAuthRequired(message), socket.awaitsAuthRetry(id) { return true }
            finishClaim(id, RelayMembership.claimResult(accepted: accepted, message: message))
            return true
        }
    }

    private func receiveRelayMembers(_ event: GroupWireEvent, relay url: String) {
        guard let key = relayInvite.support[url]?.relayKey else { return }
        if let list = RelayMembership.members(from: event, relayKey: key) {
            guard event.createdAt >= relayInvite.membersAt[url] ?? 0 else { return }
            relayInvite.membersAt[url] = event.createdAt
            relayMembers[url] = list
        } else if let current = relayMembers[url],
                  let next = RelayMembership.applying(event, to: current, relayKey: key), next != current {
            relayMembers[url] = next
        }
    }

    /// Account switch: everything waiting ends, nothing carries over.
    func resetRelayInvite() {
        for (_, p) in relayInvite.mints { p.continuation.resume(returning: .failure(.other(Self.accountChanged))) }
        for (_, p) in relayInvite.claims { p.continuation.resume(returning: .failed(Self.accountChanged)) }
        relayInvite.supportTasks.values.forEach { $0.cancel() }
        relayInvite = GroupRelayInviteState()
        relayMembers = [:]
    }
}
