import Foundation
#if os(iOS)
import UIKit
#endif

/// Sync pick 1 (Logen, 2026-11-12): the vault sends your phone's posts.
/// Exactly one device blasts each note: the vault if it confirms within
/// `VaultHandoffDecision.hold`, otherwise the phone.
///
/// The phone opens a websocket to its vault's mesh address with a kind 24242
/// `publish` token signed by this device's mesh key (never the account key),
/// waits for the vault's `["NOTICE", "publish-for-me: on"]`, then sends
/// `["EVENT", note]` and waits for its OK (haven-go mesh_publish.go). A
/// refused dial or upgrade, or any other first frame, falls back at once.
enum VaultPublishHandoff {
    /// The one gate for handing posts to the vault: true when a mesh vault
    /// is configured and dialed. A "Send through my vault" setting belongs
    /// here, and only here.
    static func isEnabled(config: HavenConfig) -> Bool {
        meshVault(config: config) != nil
    }

    /// The vault postEvent hands notes to, or nil to post as before.
    static func vault(config: HavenConfig) -> RelayConfiguration.MacMeshRelay? {
        isEnabled(config: config) ? meshVault(config: config) : nil
    }

    /// The first mesh Vault in Desktop Vaults order that answered this
    /// session's dial (§2.2 rule 3; RelayConfiguration.dialedVault, as
    /// blastrRelays). Only the iPhone/iPad dials one; a Mac build has none.
    private static func meshVault(config: HavenConfig) -> RelayConfiguration.MacMeshRelay? {
        #if os(iOS)
        return RelayConfiguration.dialedVault(config: config, mesh: RelayConfiguration.macMeshRelay)
        #else
        return nil
        #endif
    }

    /// Hands `message` (the `["EVENT", note]` frame) to `vault` and reports
    /// who sends the note, once, on the main thread. Never logs the vault's
    /// address: its path is the engine's token.
    static func handOff(eventId: String, message: String, to vault: RelayConfiguration.MacMeshRelay,
                        completion: @escaping (VaultHandoffDecision) -> Void) {
        // The vault takes each token id once: a random word keeps them apart.
        guard let url = URL(string: vault.url),
              let tags = MeshKeyAuth.publishTags(receiver: vault.npub),
              let auth = MeshKeySigner.authorization(kind: 24242, content: "Publish \(UUID().uuidString.prefix(8))", tags: tags)
        else {
            DispatchQueue.main.async { completion(.phoneSends) }
            return
        }
        // While held, the note is only in memory: keep the app running
        // through the hold if it is locked or left (Tron, PR 1970 S1).
        let ending = HoldTask.begin()
        Attempt(eventId: eventId, completion: { decision in
            completion(decision)
            ending()
        }).start(url: url, auth: auth, message: message)
    }

    /// A background task for one hold; the returned closure ends it, once.
    private enum HoldTask {
        static func begin() -> () -> Void {
            #if os(iOS)
            let lock = NSLock()
            var id = UIBackgroundTaskIdentifier.invalid
            let end = {
                lock.lock(); let current = id; id = .invalid; lock.unlock()
                if current != .invalid { UIApplication.shared.endBackgroundTask(current) }
            }
            let started = UIApplication.shared.beginBackgroundTask(withName: "Vault hand-off", expirationHandler: end)
            lock.lock(); id = started; lock.unlock()
            return end
            #else
            return {}
            #endif
        }
    }

    /// One hand-off: one socket, one answer. Kept alive by its own callbacks
    /// and the hold timer. The note is sent only after the vault's first
    /// frame says it will send it (`VaultHandoffDecision.publishNotice`).
    private final class Attempt {
        private let eventId: String
        private let completion: (VaultHandoffDecision) -> Void
        private let lock = NSLock()
        private var finished = false
        private var sawPublishNotice = false
        private var session: URLSession?
        private var task: URLSessionWebSocketTask?

        init(eventId: String, completion: @escaping (VaultHandoffDecision) -> Void) {
            self.eventId = eventId
            self.completion = completion
        }

        func start(url: URL, auth: String, message: String) {
            var request = URLRequest(url: url, timeoutInterval: VaultHandoffDecision.hold)
            request.setValue(RelayUserAgent.value, forHTTPHeaderField: "User-Agent")
            request.setValue("Nostr \(auth)", forHTTPHeaderField: "Authorization")
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = VaultHandoffDecision.hold
            let session = URLSession(configuration: config)
            let task = session.webSocketTask(with: request)
            lock.lock()
            self.session = session
            self.task = task
            lock.unlock()
            task.resume()
            // A refused dial or a 401/403/409 upgrade fails this receive at
            // once, and the phone sends.
            receiveFirst(task, message: message)
            DispatchQueue.main.asyncAfter(deadline: .now() + VaultHandoffDecision.hold) { [self] in
                lock.lock(); let saw = sawPublishNotice; lock.unlock()
                finish(VaultHandoffDecision.decide(sawPublishNotice: saw, connected: saw, accepted: nil,
                                                   message: nil, timedOut: true))
            }
        }

        /// The vault's first frame: the publish notice, or the phone sends
        /// now (an older vault, or one that did not take the token).
        private func receiveFirst(_ task: URLSessionWebSocketTask, message: String) {
            task.receive { [self] result in
                guard case .success(let frame) = result, let text = Self.text(frame),
                      VaultHandoffDecision.isPublishNotice(frame: text) else {
                    finish(.phoneSends)
                    return
                }
                lock.lock(); sawPublishNotice = true; lock.unlock()
                task.send(.string(message)) { [self] error in
                    if error != nil { finish(.phoneSends) }
                }
                receiveOK(task)
            }
        }

        private func receiveOK(_ task: URLSessionWebSocketTask) {
            task.receive { [self] result in
                guard case .success(let frame) = result else {
                    finish(.phoneSends)
                    return
                }
                if let text = Self.text(frame), let ok = VaultHandoffDecision.okAnswer(frame: text, eventId: eventId) {
                    finish(VaultHandoffDecision.decide(sawPublishNotice: true, connected: true, accepted: ok.accepted,
                                                       message: ok.message, timedOut: false))
                } else {
                    receiveOK(task) // another NOTICE, another note's OK: keep listening
                }
            }
        }

        private static func text(_ frame: URLSessionWebSocketTask.Message) -> String? {
            switch frame {
            case .string(let s): return s
            case .data(let d): return String(data: d, encoding: .utf8)
            @unknown default: return nil
            }
        }

        private func finish(_ decision: VaultHandoffDecision) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let task = self.task, session = self.session
            self.task = nil
            self.session = nil
            lock.unlock()
            task?.cancel(with: .normalClosure, reason: nil)
            session?.invalidateAndCancel()
            #if DEBUG
            print("VaultPublishHandoff: \(eventId.prefix(8)) → \(decision)")
            #endif
            DispatchQueue.main.async { [completion] in completion(decision) }
        }
    }
}

extension VaultPublishHandoff {
    /// A note postEvent hands to the vault, and how it is sent
    /// (VaultHandoffDecision.handoffPlan).
    struct Plan {
        let vault: RelayConfiguration.MacMeshRelay
        let relays: PublishTargets.Plan
    }
}

extension NostrService {
    /// The hand-off for `event`, or nil to post as before with no delay:
    /// a regular kind (VaultHandoffDecision.handsOff), a mesh vault
    /// (VaultPublishHandoff.isEnabled), and the author's kind 10002 write
    /// relays known now (Tron, PR 1970 M1).
    /// Only the owner's side: the vault sends on its own blast list, the
    /// owner's (haven-go `publishForMe`), so another account's note never
    /// goes there (#3939, Tron M3).
    func vaultHandoff(for event: NostrEvent) -> VaultPublishHandoff.Plan? {
        guard VaultHandoffDecision.handsOff(kind: event.kind),
              ConfigService.shared.config.ownRelayBlasts(author: event.pubkey),
              let vault = VaultPublishHandoff.vault(config: ConfigService.shared.config),
              let relays = VaultHandoffDecision.handoffPlan(
                authorWriteRelays: outboxRelays[event.pubkey], appWriteRelays: directBroadcastRelays(for: event))
        else { return nil }
        return .init(vault: vault, relays: relays)
    }

    /// Steps 1, 1b and 3 of postEvent for a handed-off note. The author's
    /// own write relays get it at once, and their OK is the outcome; the
    /// vault's answer decides only the rest. The vault sends it: the phone's
    /// relay keeps a `?pulled=1` copy (stored, not blasted) and nothing more
    /// goes out. Otherwise the phone's relay gets it on the plain address
    /// (blasted, retried) and the phone sends the fan-out itself.
    func postThroughVault(_ event: NostrEvent, eventDict: [String: Any], message: String,
                          handoff: VaultPublishHandoff.Plan,
                          onBroadcastOutcome: ((BroadcastTally.Outcome) -> Void)?) {
        if let onBroadcastOutcome {
            broadcastConfirmed(eventDict, to: handoff.relays.confirmed, attemptsLeft: 3, completion: onBroadcastOutcome)
        } else {
            broadcastRawEvent(eventDict, to: handoff.relays.confirmed)
        }
        VaultPublishHandoff.handOff(eventId: event.id, message: message, to: handoff.vault) { [weak self] decision in
            #if os(iOS)
            // After the decision, as Android: a ?pulled=1 copy reaching the
            // same Mac first would make every hand-off a "duplicate:".
            HomeVaultSender.shared.enqueue(eventDict: eventDict)
            #endif
            guard let self else { return }
            switch decision {
            case .vaultSends: self.keepHandedOffNote(eventDict)
            case .phoneSends: self.writeToOwnRelay(message, eventId: event.id)
            }
            let rest = VaultHandoffDecision.relaysAfterHold(decision, plan: handoff.relays)
            if !rest.isEmpty { self.broadcastRawEvent(eventDict, to: rest) }
        }
    }

    /// The vault took the note and sends it: the phone's own relay keeps a
    /// copy through `?pulled=1`, so it is stored here and never blasted
    /// (PulledInjection). Nothing is written while the relay is not up; the
    /// vault has the note.
    /// Also another account's note (postEvent step 1, #3939).
    func keepHandedOffNote(_ eventDict: [String: Any]) {
        let relayReady = RelayProcessManager.shared.isRunning && !RelayProcessManager.shared.isBooting
        guard relayReady, let url = PulledInjection.url(ConfigService.shared.config.nostrURL) else { return }
        broadcastRawEvent(eventDict, to: [url.absoluteString])
    }
}
