import Foundation

/// A group's older messages, a page at a time as the reader scrolls up
/// (`ChatMessageList`), and the ones missed while the connection was down.
/// Android twin: service/groups/GroupService.kt.
extension GroupService {
    /// How long a page may take before the chat offers to ask again.
    private static let olderDeadline: TimeInterval = 10

    /// The next page of older messages; does nothing while one is on its way.
    func loadOlder(_ ref: GroupRef) {
        guard let state = states[ref], state.loaded, state.older == .ask || state.older == .retry,
              histories[ref]?.asking == nil else { return }
        guard let oldest = state.timeline.messages.first?.createdAt else {
            states[ref]?.older = .nothing
            return
        }
        let sub = subId("go")
        var history = histories[ref] ?? GroupHistory()
        let until = history.ask(sub, oldest: Int64(oldest))
        histories[ref] = history
        states[ref]?.older = .loading
        subscriptions[sub] = (ref, .older)
        let socket = socket(for: ref.relayURL)
        socket.requestOnce(sub, filters: [GroupFrames.contentFilter(ref, until: Int(until))])
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.olderDeadline) { [weak self] in
            guard let self, gen == self.generation, self.subscriptions[sub] != nil else { return }
            self.olderGaveUp(sub, ref: ref)
        }
    }

    /// A message of an older page, or of the live subscription.
    func noteHistory(_ message: GroupMessage, ref: GroupRef, role: SubRole) {
        var history = histories[ref] ?? GroupHistory()
        let time = Int64(message.createdAt)
        if role == .older {
            history.arrived(message.id, at: time)
        } else {
            history.liveArrived(message.id, at: time)
        }
        histories[ref] = history
    }

    /// EOSE of a page.
    func olderEnded(_ sub: String, ref: GroupRef) {
        endOlder(sub, ref: ref)
        let next = histories[ref]?.ended() ?? .nothingOlder
        states[ref]?.older = next == .nothingOlder ? .nothing : .ask
        askForReactions(ref)
        if next == .askNow { loadOlder(ref) }
    }

    /// The live subscription's stored messages are all in.
    func liveEnded(_ ref: GroupRef) {
        let wasLoaded = states[ref]?.loaded == true
        states[ref]?.loaded = true
        let hasGap = histories[ref]?.liveEnded() ?? false
        if !wasLoaded { states[ref]?.older = .ask }
        guard hasGap else { return }
        // Asked before the line dropped: no answer to that will come.
        if let lost = histories[ref]?.asking {
            guard histories[ref]?.askingIsLost == true else { return }
            olderGaveUp(lost, ref: ref)
        }
        states[ref]?.older = .ask
        loadOlder(ref)
    }

    /// Refused, or no answer: not the same as nothing older.
    func olderGaveUp(_ sub: String, ref: GroupRef) {
        endOlder(sub, ref: ref)
        histories[ref]?.gaveUp()
        states[ref]?.older = .retry
    }

    private func endOlder(_ sub: String, ref: GroupRef) {
        subscriptions[sub] = nil
        sockets[ref.relayURL]?.endRequest(sub)
    }

    /// The live subscription brings the group's newest reactions only: these
    /// are the ones on messages an older page brought.
    private func askForReactions(_ ref: GroupRef) {
        guard let messages = states[ref]?.timeline.messages else { return }
        let new = messages.map(\.id).filter { !reactionsAsked[ref, default: []].contains($0) }
        // The first page's come with the live subscription.
        let ids = new.prefix(GroupFrames.pageSize)
        guard !ids.isEmpty else { return }
        reactionsAsked[ref, default: []].formUnion(ids)
        let sub = subId("gx")
        subscriptions[sub] = (ref, .olderReactions)
        socket(for: ref.relayURL).requestOnce(sub, filters: [GroupFrames.reactionsFilter(ref, on: Array(ids))])
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.olderDeadline) { [weak self] in
            guard let self, gen == self.generation, self.subscriptions[sub] != nil else { return }
            self.endOlder(sub, ref: ref)
        }
    }

    func olderReactionsEnded(_ sub: String, ref: GroupRef) { endOlder(sub, ref: ref) }

    /// The group was left, asked again from scratch, or the account changed.
    func forgetHistory(_ ref: GroupRef) {
        histories[ref] = nil
        reactionsAsked[ref] = nil
        for (id, sub) in subscriptions where sub.ref == ref && (sub.role == .older || sub.role == .olderReactions) {
            endOlder(id, ref: ref)
        }
    }
}
