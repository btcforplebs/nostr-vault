import SwiftUI
import Combine

extension NoteDetailView {
    /// The thread root's author: from the opened note's tags, else the root
    /// note if it is loaded.
    var threadRootAuthor: String? {
        ThreadReadRelays.rootAuthor(noteId: note.id, notePubkey: note.pubkey, kind: note.kind,
                                    tags: note.tags, rootId: threadRootId)
            ?? feedService.findNote(id: threadRootId)?.pubkey
    }

    /// This device's relay, your read relays, and `author`'s first inbox
    /// relays, where replies and reactions to them are sent (NIP-65). An
    /// unknown list is asked of the directory for the next look. While the
    /// engine runs it asks the author's relays itself (`askEngineForThread`),
    /// so the sockets here are this device's and yours only (lane A-L).
    func threadReadURLs(author: String?, withAuthorInbox: Bool? = nil) -> [URL] {
        var inbox: [String] = []
        if let author, withAuthorInbox ?? EngineFallback.active {
            if let known = nostrService.relayLists[author] { inbox = known } else { nostrService.relayListsFor([author]) }
        }
        return ThreadReadRelays.urls(local: configService.config.nostrURL, read: configService.config.readRelays,
                                     authorInbox: inbox).compactMap { URL(string: $0) }
    }

    func fetchReplies() {
        guard !isLoadingReplies else { return }
        isLoadingReplies = true
        LoadTiming.threadOpened(threadRootId)
        // A refresh replaces the live subscriptions rather than doubling them.
        replyClients.forEach { $0.disconnect() }
        replyClients.removeAll()

        // Try local relay AND external relays to find replies
        let relayURLs = threadReadURLs(author: threadRootAuthor)

        let subId = "replies-\(UUID().uuidString.prefix(8))"
        let activeClients = relayURLs.map { openReplyClient($0, subId: subId) }
        replyClients = activeClients
        askEngineForThread(subId: subId, opened: activeClients)

        // Reveal whatever has arrived after 6 seconds even if no relay has
        // finished. The subscriptions stay open: later replies stream in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
            self.stage.whenResting {
                if self.isLoadingReplies { self.flushPendingReplies() }
            }
        }
    }

    /// One relay's live replies subscription for this thread.
    private func openReplyClient(_ url: URL, subId: String) -> WebSocketClient {
        let client = WebSocketClient()
        client.isTemporary = true // Clean up when done
        // NIP-42 on your own relays: a refused REQ is signed for and sent again.
        client.answerRelayAuth()

        client.messageSubject
            .receive(on: DispatchQueue.main)
            .sink { msg in
                self.handleReplyMessage(msg, client: client)
            }
            .store(in: &cancellables)

        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { state in
                if state == .connected {
                    let targetRootId = self.threadRootId
                    let activeFocusId = self.focusedNoteId.isEmpty ? self.note.id : self.focusedNoteId
                    
                    let repliesFilter: [String: Any] = ["kinds": [1], "#e": [targetRootId], "limit": 150]
                    // NIP-22 comments name the thread root in uppercase E,
                    // so one filter reaches them at any depth.
                    let commentsFilter: [String: Any] = ["kinds": [NIP10Thread.commentKind], "#E": [targetRootId], "limit": 150]
                    let engagementFilter: [String: Any] = ["kinds": [6, 7, 9735], "#e": [activeFocusId], "limit": 150]
                    var filters: [[String: Any]] = [repliesFilter, commentsFilter, engagementFilter]
                    if let coord = self.threadRootCoordinate {
                        filters.append(["kinds": [NIP10Thread.commentKind], "#A": [coord], "limit": 150])
                    }
                    // Other responses: quotes of any kind (#q), and
                    // highlights / voice replies pointing at the root.
                    filters.append(["#q": [targetRootId], "limit": 50])
                    filters.append(["kinds": Self.otherResponseKinds, "#e": [targetRootId], "limit": 50])
                    // An article's highlights name it by address, not by
                    // this version's id, so `#e` alone never finds them.
                    if let coord = self.threadRootCoordinate {
                        filters.append(["kinds": Self.otherResponseKinds, "#a": [coord], "limit": 50])
                    }
                    let req = (["REQ", subId] as [Any]) + filters.map { $0 as Any }
                    if let data = try? JSONSerialization.data(withJSONObject: req),
                       let str = String(data: data, encoding: .utf8) {
                        client.send(text: str)
                    }
                }
            }
            .store(in: &cancellables)

        client.connect(url: url)
        return client
    }

    /// The engine's answer for the root and the opened note (lane A-L): their
    /// replies, reactions and zaps from the authors' own relays, and the
    /// notes themselves when nothing here has them. Read like any relay's.
    ///
    /// When the engine can't answer, the old path: the root author's inbox
    /// relays as sockets too, on this same subscription, unless a refresh
    /// has replaced `opened` meanwhile.
    private func askEngineForThread(subId: String, opened: [WebSocketClient]) {
        guard !EngineFallback.active else { return }
        let rootId = threadRootId
        let focusId = focusedNoteId.isEmpty ? note.id : focusedNoteId
        let hint = ParentLookupRelays.hints(note.tags).first { $0.id == rootId }
        let asks = [EngineThread.Ask(id: rootId, author: threadRootAuthor, hint: hint?.relay),
                    EngineThread.Ask(id: focusId, author: focusId == note.id ? note.pubkey : nil, hint: nil)]
        Task {
            guard let frames = await EngineThread.frames(asks, subId: "engine-thread") else {
                await MainActor.run {
                    guard self.replyClients.elementsEqual(opened, by: ===) else { return }
                    let author = self.threadRootAuthor
                    let have = Set(self.threadReadURLs(author: author, withAuthorInbox: false))
                    let extra = self.threadReadURLs(author: author, withAuthorInbox: true).filter { !have.contains($0) }
                    self.replyClients += extra.map { self.openReplyClient($0, subId: subId) }
                }
                return
            }
            // The asked notes come back too; this page already has them.
            for item in frames where item.id != rootId && item.id != focusId {
                handleReplyMessage(item.frame, client: nil)
            }
            LoadTiming.threadReplies(rootId, replies: frames.count, via: "engine")
        }
    }

    /// One more note's replies, reactions and zaps from the engine (a focus
    /// change, an engagement refresh): the author's relays are no longer
    /// sockets here while it runs (`threadReadURLs`).
    private func askEngine(about id: String, author: String?) {
        guard !EngineFallback.active else { return }
        Task {
            guard let frames = await EngineThread.frames([EngineThread.Ask(id: id, author: author, hint: nil)],
                                                         subId: "engine-note") else { return }
            for item in frames where item.id != id { handleReplyMessage(item.frame, client: nil) }
        }
    }

    /// Highlights (9802) and voice replies (1244) go below the fold.
    static let otherResponseKinds = [9802, 1244]

    /// A response that isn't a thread row: a quote (a `q` tag on the root,
    /// and not itself a reply), a highlight, a voice reply, or any other
    /// kind that points at the root. Replies, comments, reactions, reposts
    /// and zaps are handled where they always were.
    private func isOtherResponse(kind: Int, tags: [[String]]) -> Bool {
        if [1, NIP10Thread.commentKind, 6, 7, 9735].contains(kind) {
            guard kind == 1 else { return false }
            let quotesRoot = tags.contains { $0.count >= 2 && $0[0] == "q" && $0[1] == threadRootId }
            return quotesRoot && NIP10Thread.parentEventId(kind: kind, tags: tags) == nil
        }
        return true
    }

    private func handleReplyMessage(_ msg: String, client: WebSocketClient?) {
        // It can change heights: not under a finger, a coast or a tap's move.
        guard stage.isResting else {
            stage.whenResting { self.handleReplyMessage(msg, client: client) }
            return
        }
        guard let frame = RelayFrame.parse(msg) else { return }
        let type = frame.type, json = frame.json

        if type == "EVENT", json.count >= 3,
           let ev = json[2] as? [String: Any],
           let id = ev["id"] as? String,
           let pubkey = ev["pubkey"] as? String,
           let content = ev["content"] as? String,
           let createdAt = ev["created_at"] as? Int64,
           let kind = ev["kind"] as? Int,
           let tags = ev["tags"] as? [[String]] {
            // A deleted post never comes back as a parent or a reply.
            if feedService.isDeleted(id) { return }

            // Reactions, reposts and zaps count only on the note in focus:
            // `#e` and the engine's thread answer bring the root's too.
            if [6, 7, 9735].contains(kind),
               !EngagementTarget.isFor(focusedNoteId.isEmpty ? note.id : focusedNoteId, kind: kind, tags: tags) {
                return
            }

            if isOtherResponse(kind: kind, tags: tags) {
                // Shown as "<name> highlighted this": it must really be theirs.
                if !otherResponses.contains(where: { $0.id == id }),
                   NostrEventVerifier.isValid(ev),
                   !FeedNote.isNoiseOrSpam(content: content, tags: tags) {
                    otherResponses.append(FeedNote(
                        id: id, pubkey: pubkey, content: content,
                        createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
                        tags: tags, kind: kind
                    ))
                    otherResponses.sort { $0.createdAt > $1.createdAt }
                    if nostrService.profiles[pubkey] == nil {
                        nostrService.fetchMissingProfiles(for: [pubkey])
                    }
                }
            } else if kind == 1 || kind == NIP10Thread.commentKind {
                let reply = FeedNote(
                    id: id,
                    pubkey: pubkey,
                    content: content,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
                    tags: tags,
                    kind: kind
                )

                if !FeedNote.isNoiseOrSpam(content: content, tags: tags) {
                    LoadTiming.threadReply(threadRootId, id: id)
                    if isLoadingReplies {
                        // Buffer while loading — all revealed at once on EOSE
                        if !pendingReplies.contains(where: { $0.id == id }) {
                            pendingReplies.append(reply)
                        }
                    } else {
                        // Already revealed — late arrivals added directly
                        threadReplyNotes = ThreadReplyKeep.merged(threadReplyNotes, adding: [reply])
                        if !feedService.hasNoteOrPending(id: id) {
                            feedService.addNoteSoon(reply)
                        }
                    }

                    // Pre-fetch profile so it's ready by reveal time
                    if nostrService.profiles[pubkey] == nil {
                        nostrService.fetchMissingProfiles(for: [pubkey])
                    }
                }
            } else if kind == 7 {
                if !self.detailedReactions.contains(where: { $0.id == id }) {
                    if let evData = try? JSONSerialization.data(withJSONObject: ev),
                       let event = try? JSONDecoder().decode(NostrEvent.self, from: evData) {
                        self.detailedReactions.append(event)
                        if nostrService.profiles[pubkey] == nil {
                            nostrService.fetchMissingProfiles(for: [pubkey])
                        }
                    }
                }
            } else if kind == 6 {
                if !self.detailedReposts.contains(where: { $0.id == id }) {
                    if let evData = try? JSONSerialization.data(withJSONObject: ev),
                       let event = try? JSONDecoder().decode(NostrEvent.self, from: evData) {
                        self.detailedReposts.append(event)
                        if nostrService.profiles[pubkey] == nil {
                            nostrService.fetchMissingProfiles(for: [pubkey])
                        }
                    }
                }
            } else if kind == 9735 {
                if !self.detailedZaps.contains(where: { $0.id == id }) {
                    if let evData = try? JSONSerialization.data(withJSONObject: ev),
                       let event = try? JSONDecoder().decode(NostrEvent.self, from: evData) {
                        self.detailedZaps.append(event)
                        if let descJson = event.tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
                           let descData = descJson.data(using: .utf8),
                           let zapReq = try? JSONSerialization.jsonObject(with: descData) as? [String: Any],
                           let senderPubkey = zapReq["pubkey"] as? String {
                            if nostrService.profiles[senderPubkey] == nil {
                                nostrService.fetchMissingProfiles(for: [senderPubkey])
                            }
                        }
                    }
                }
            }
        } else if type == "EOSE" {
            // Stored replies are all in; stay subscribed for new ones.
            if isLoadingReplies {
                flushPendingReplies()
            }
        }
    }

    private func flushPendingReplies() {
        LoadTiming.threadReplies(threadRootId, replies: pendingReplies.count, via: "flush")
        threadReplyNotes = ThreadReplyKeep.merged(threadReplyNotes, adding: pendingReplies)
        // Add all buffered replies to feedService at once: one publish
        feedService.addNotes(pendingReplies.filter { feedService.findNote(id: $0.id) == nil })
        pendingReplies.removeAll()

        // Once the reader has the page, unanimated: see `revealParents`.
        withAnimation(stage.readerHasIt ? nil : Motion.fade) {
            isLoadingReplies = false
        }
    }

    /// Fetch replies specifically for a given note ID (used when focus changes within the thread).
    /// The initial fetchReplies() queries by thread root; this catches any replies that only
    /// reference this specific note and not the root (e.g. legacy clients).
    func fetchRepliesForNote(_ noteId: String) {
        let relayURLs = threadReadURLs(author: feedService.findNote(id: noteId)?.pubkey)

        let subId = "focus-replies-\(UUID().uuidString.prefix(8))"
        // The engine's ask for this note rides fetchEngagement, which a
        // focus change calls with it: its answer carries the replies too.

        for url in relayURLs {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()

            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { msg in self.stage.whenResting {
                    guard let frame = RelayFrame.parse(msg) else { return }
                    let type = frame.type, json = frame.json

                    if type == "EVENT", json.count >= 3,
                       let ev = json[2] as? [String: Any],
                       let id = ev["id"] as? String,
                       let pubkey = ev["pubkey"] as? String,
                       let content = ev["content"] as? String,
                       let createdAt = ev["created_at"] as? Int64,
                       let kind = ev["kind"] as? Int,
                       let tags = ev["tags"] as? [[String]],
                       kind == 1 || kind == NIP10Thread.commentKind {

                        let reply = FeedNote(
                            id: id,
                            pubkey: pubkey,
                            content: content,
                            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
                            tags: tags,
                            kind: kind
                        )

                        if !FeedNote.isNoiseOrSpam(content: content, tags: tags) {
                            self.threadReplyNotes = ThreadReplyKeep.merged(self.threadReplyNotes, adding: [reply])
                            if !self.feedService.hasNoteOrPending(id: id) {
                                self.feedService.addNoteSoon(reply)
                            }
                        }

                        if self.nostrService.profiles[pubkey] == nil {
                            self.nostrService.fetchMissingProfiles(for: [pubkey])
                        }
                    } else if type == "EOSE" {
                        client.disconnect()
                    }
                } }
                .store(in: &cancellables)

            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        let filter: [String: Any] = ["kinds": [1, NIP10Thread.commentKind], "#e": [noteId], "limit": 150]
                        let req = ["REQ", subId, filter] as [Any]
                        if let data = try? JSONSerialization.data(withJSONObject: req),
                           let str = String(data: data, encoding: .utf8) {
                            client.send(text: str)
                        }
                    }
                }
                .store(in: &cancellables)

            client.connect(url: url)

            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                client.disconnect()
            }
        }
    }

    func fetchEngagement(for eventId: String) {
        let relayURLs = threadReadURLs(author: eventId == note.id ? note.pubkey : feedService.findNote(id: eventId)?.pubkey)

        let subId = "eng-\(eventId.prefix(6))-\(UUID().uuidString.prefix(4))"
        askEngine(about: eventId, author: eventId == note.id ? note.pubkey : feedService.findNote(id: eventId)?.pubkey)
        
        for url in relayURLs {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()

            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { msg in
                    self.handleReplyMessage(msg, client: client)
                }
                .store(in: &cancellables)

            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        let filter: [String: Any] = ["kinds": [6, 7, 9735], "#e": [eventId], "limit": 100]
                        let req = ["REQ", subId, filter] as [Any]
                        if let data = try? JSONSerialization.data(withJSONObject: req),
                           let str = String(data: data, encoding: .utf8) {
                            client.send(text: str)
                        }
                    }
                }
                .store(in: &cancellables)

            client.connect(url: url)

            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                client.disconnect()
            }
        }
    }
}
