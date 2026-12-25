import SwiftUI
import Combine

extension NoteDetailView {
    // MARK: - Expanded Thread Engagement

    /// All note IDs in the current thread (parents + focused + all replies).
    private var allThreadNoteIds: Set<String> {
        var ids = Set(dynamicParents.map(\.id))
        ids.insert(focusedNote.id)
        // BFS to collect all reply IDs
        var queue = [focusedNote.id]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let children = feedService.notes.filter { $0.parentEventId == current }
            for child in children {
                if ids.insert(child.id).inserted {
                    queue.append(child.id)
                }
            }
        }
        return ids
    }

    func fetchAllThreadEngagement() {
        let noteIds = Array(allThreadNoteIds)
        guard !noteIds.isEmpty else { return }
        isLoadingExpandedEngagement = true

        var relayURLs: [URL] = [configService.config.nostrURL].compactMap { URL(string: $0) }
        let externalStrs = configService.config.readRelays
        relayURLs.append(contentsOf: externalStrs.compactMap { URL(string: $0) })

        // One request per small batch of notes, sent one after another on
        // each relay, so every batch gets its own `limit`.
        let requests = ThreadEngagementQuery.requests(
            for: noteIds,
            subscriptionPrefix: "thread-eng-\(UUID().uuidString.prefix(6))"
        )
        let threadIds = Set(noteIds)
        let timeout = min(6.0 + 2.0 * Double(requests.count - 1), 20.0)

        for url in relayURLs {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()
            var nextRequest = 0

            func sendNextRequest() {
                guard nextRequest < requests.count else {
                    client.disconnect()
                    isLoadingExpandedEngagement = false
                    return
                }
                let request = requests[nextRequest]
                nextRequest += 1
                let req = ["REQ", request.subscriptionId, request.filter] as [Any]
                if let data = try? JSONSerialization.data(withJSONObject: req),
                   let str = String(data: data, encoding: .utf8) {
                    client.send(text: str)
                }
            }

            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { msg in
                    self.handleExpandedEngagementMessage(msg, threadIds: threadIds) { subId in
                        guard nextRequest > 0, subId == requests[nextRequest - 1].subscriptionId else { return }
                        let req = ["CLOSE", subId]
                        if let data = try? JSONSerialization.data(withJSONObject: req),
                           let str = String(data: data, encoding: .utf8) {
                            client.send(text: str)
                        }
                        sendNextRequest()
                    }
                }
                .store(in: &cancellables)

            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected, nextRequest == 0 {
                        sendNextRequest()
                    }
                }
                .store(in: &cancellables)

            client.connect(url: url)

            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                client.disconnect()
                if self.isLoadingExpandedEngagement {
                    self.isLoadingExpandedEngagement = false
                }
            }
        }
    }

    private func handleExpandedEngagementMessage(_ msg: String, threadIds: Set<String>, onEOSE: (String) -> Void) {
        guard let frame = RelayFrame.parse(msg) else { return }
        // At once: the next batch is asked for on it, and the socket closes
        // after a while. A reader who keeps scrolling must not lose the rest.
        if frame.type == "EOSE", frame.json.count >= 2, let subId = frame.json[1] as? String {
            onEOSE(subId)
            return
        }
        // Likes make rows taller: not under a finger, a coast or a tap's move.
        stage.whenResting { self.addExpandedEngagement(frame, threadIds: threadIds) }
    }

    private func addExpandedEngagement(_ frame: (type: String, json: [Any]), threadIds: Set<String>) {
        let type = frame.type, json = frame.json

        if type == "EVENT", json.count >= 3,
           let ev = json[2] as? [String: Any],
           let id = ev["id"] as? String,
           let pubkey = ev["pubkey"] as? String,
           let kind = ev["kind"] as? Int,
           let tags = ev["tags"] as? [[String]] {

            // The note this engagement is for (last e tag for a reaction,
            // NIP-25); one outside the thread is not counted on any row.
            guard let targetNoteId = EngagementTarget.noteId(kind: kind, tags: tags),
                  threadIds.contains(targetNoteId) else { return }

            guard let evData = try? JSONSerialization.data(withJSONObject: ev),
                  let event = try? JSONDecoder().decode(NostrEvent.self, from: evData) else { return }

            if kind == 7 {
                if !(perNoteReactions[targetNoteId]?.contains(where: { $0.id == id }) ?? false) {
                    perNoteReactions[targetNoteId, default: []].append(event)
                }
            } else if kind == 6 {
                if !(perNoteReposts[targetNoteId]?.contains(where: { $0.id == id }) ?? false) {
                    perNoteReposts[targetNoteId, default: []].append(event)
                }
            } else if kind == 9735 {
                if !(perNoteZaps[targetNoteId]?.contains(where: { $0.id == id }) ?? false),
                   let recipientPubkey = tags.first(where: { $0.count >= 2 && $0[0] == "p" })?[1] {
                    Task {
                        guard await ZapValidationService.isValidReceipt(pubkey: pubkey, recipientPubkey: recipientPubkey) else { return }
                        stage.whenResting {
                            if !(self.perNoteZaps[targetNoteId]?.contains(where: { $0.id == id }) ?? false) {
                                self.perNoteZaps[targetNoteId, default: []].append(event)
                            }
                        }
                    }
                }
            }

            if nostrService.profiles[pubkey] == nil {
                nostrService.fetchMissingProfiles(for: [pubkey])
            }
            // For zaps, also fetch the sender profile
            if kind == 9735,
               let descJson = tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
               let descData = descJson.data(using: .utf8),
               let zapReq = try? JSONSerialization.jsonObject(with: descData) as? [String: Any],
               let senderPubkey = zapReq["pubkey"] as? String,
               nostrService.profiles[senderPubkey] == nil {
                nostrService.fetchMissingProfiles(for: [senderPubkey])
            }
        }
    }

    // MARK: - Per-Note Engagement Helpers

    func groupedReactionsForNote(_ noteId: String) -> [ReactionGrouping.Group] {
        if configService.config.zapsOnlyMode { return [] }
        let reactions = (perNoteReactions[noteId] ?? []).map { (content: $0.content, pubkey: $0.pubkey, createdAt: $0.created_at, tags: $0.tags) }
        return ReactionGrouping.groups(tagged: reactions)
    }

    func zapTotalForNote(_ noteId: String) -> (count: Int, sats: Int64) {
        let zaps = perNoteZaps[noteId] ?? []
        var totalSats: Int64 = 0
        for zap in zaps {
            totalSats += Int64(LiveChat.zapAmountSats(receiptTags: zap.tags))
        }
        return (count: zaps.count, sats: totalSats)
    }

    func repostCountForNote(_ noteId: String) -> Int {
        Set((perNoteReposts[noteId] ?? []).map(\.pubkey)).count
    }

    private func blockUser(hexPubkey: String) {
        guard let data = Bech32.hexToData(hexPubkey),
              let npub = Bech32.encode(hrp: "npub", data: data) else { return }
        configService.blockProfile(npub)
        nostrService.objectWillChange.send()
        presentationMode.wrappedValue.dismiss()
    }
    
    private func repostNote() {
        PendingPostManager.shared.startRepost(sourceNote: note, nostrService: nostrService)
    }

    private func getLightingAddress(for pubkey: String) -> String? {
        guard let profile = nostrService.profiles[pubkey] else { return nil }
        return ZapAddress.of(lud16: profile.lud16, lud06: profile.lud06)
    }
    
    private func zapNote(lud16: String, amount: Int? = nil) async {
        let amountSats = amount ?? (ConfigService.shared.config.quickZapSats)
        let account = feedService.loadedSnapshotNpub

        do {
            try await ZapService.shared.zapNote(
                noteId: note.id,
                notePubkey: note.pubkey,
                lud16: lud16,
                amountSats: amountSats
            )
            await MainActor.run {
                feedService.recordZap(noteId: note.id, sats: amountSats, account: account)
            }
            // Re-fetch engagement after a delay so the zap receipt has time to propagate
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run {
                fetchEngagement(for: note.id)
            }
        } catch {
            print("Zap failed: \(error.localizedDescription)")
        }
    }
}
