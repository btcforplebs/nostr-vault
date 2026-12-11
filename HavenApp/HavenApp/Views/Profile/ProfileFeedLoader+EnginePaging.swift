import Foundation

/// A profile's older posts through the engine (lane A-X2, twin of Android's
/// `relayloading/EngineProfile.kt` paging). The engine asks the person's
/// write relays from its directory, each relay from its own cursor, and
/// stores a follow's posts in /feed, where this page's open /feed REQ shows
/// them; a stranger's come back in the answer and are shown here. Each page
/// asks from the bottom of what is shown: the engine's own cursors win over
/// it, so a relay cut short still fills its gap.
///
/// While the engine is down (`EngineFallback`) or can't answer, the page
/// goes to the relays with the per-relay cursors (#3489), as before.
extension ProfileFeedLoader {
    /// Kinds this page shows as the person's posts.
    static let enginePostKinds: Set<Int> = [1, 6, 30023, NIP88Poll.kind]

    /// The cursors the floor reads: none while the engine pages, so nothing
    /// is held back under a relay the app no longer pages.
    var floorCursors: ProfilePagingCursors {
        engineOwnsPaging ? ProfilePagingCursors(limit: cursors.limit) : cursors
    }

    /// Asks the engine for the next older page. false: the engine is down,
    /// and the caller pages the relays instead.
    func loadOlderFromEngine() -> Bool {
        guard !EngineFallback.active else {
            if engineOwnsPaging {
                engineOwnsPaging = false
                applyFloor()
            }
            return false
        }
        guard !isLoadingOlderNotes, hasMoreNotes else { return true }
        flushPendingNotes()
        if !engineOwnsPaging {
            engineOwnsPaging = true
            engineDone = false
            // What the relays' floor held comes on: the engine fills any
            // gap above it from each relay's own cursor.
            applyFloor()
        }
        guard let bottom = profileNotes.last ?? heldNotes.last else { return true }
        isLoadingOlderNotes = true
        olderPageToken &+= 1
        let token = olderPageToken
        let section = selectedSection
        let visibleBefore = currentSectionNotes.count
        let until = Int64(bottom.createdAt.timeIntervalSince1970)
        let pubkey = pubkey
        Task { [weak self] in
            let res = await EngineProfile.load(pubkey, until: until)
            guard let self, token == self.olderPageToken, self.isLoadingOlderNotes else { return }
            guard let res else {
                // The engine couldn't answer: this page goes to the relays.
                self.isLoadingOlderNotes = false
                self.engineOwnsPaging = false
                self.applyFloor()
                self.loadOlderProfileNotes(engine: false)
                return
            }
            self.showEngineEvents(res.events)
            self.engineDone = res.done
            // A follow's posts reach /feed's open REQ a moment after the
            // answer: give them that moment before counting what grew.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard token == self.olderPageToken else { return }
            self.isLoadingOlderNotes = false
            self.flushPendingNotes()
            self.applyFloor()
            self.finishEnginePage(section: section, visibleBefore: visibleBefore)
        }
        return true
    }

    /// A stranger's posts the engine brought back (opening page or older):
    /// shown as a relay's are. A follow's come through /feed instead.
    func showEngineEvents(_ events: [[String: Any]]) {
        for ev in events {
            guard let kind = ev["kind"] as? Int, Self.enginePostKinds.contains(kind),
                  (ev["pubkey"] as? String) == pubkey,
                  let data = try? JSONSerialization.data(withJSONObject: ev),
                  let event = try? JSONDecoder().decode(NostrEvent.self, from: data) else { continue }
            handleProfileNoteMessage(.event(event, subId: "engine"), relay: -1)
        }
    }

    /// As `finishOlderPage`: a page that added nothing to the tab in view
    /// pages on by itself, at most 8 times in a row.
    private func finishEnginePage(section: ProfileSection, visibleBefore: Int) {
        guard hasMoreNotes,
              currentSectionNotes.count <= visibleBefore,
              !currentSectionNotes.isEmpty,
              section == selectedSection,
              autoPagedInARow < 8 else {
            autoPagedInARow = 0
            return
        }
        autoPagedInARow += 1
        loadOlderProfileNotes()
    }
}
