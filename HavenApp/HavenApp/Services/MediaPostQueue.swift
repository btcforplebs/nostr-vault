import Foundation
import Network
import os.log
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Posts whose media is saved on this device but not yet on any outside
/// Blossom server. See `QueuedMediaPost` for why they wait instead of failing.
///
/// Retries whenever there is a reason to think a server might now answer: the
/// app comes to the foreground, the network changes, or the post's wait is
/// over. Each try uploads the whole file, so the wait doubles up to six hours
/// and the post stops by itself after ten tries or a refusal (`MediaPostRetry`);
/// the user can send it again. The queue is on disk, so a relaunch keeps it.
@MainActor
final class MediaPostQueue: ObservableObject {
    static let shared = MediaPostQueue()

    @Published private(set) var posts: [QueuedMediaPost] = []

    private let logger = Logger(subsystem: "com.bitvora.haven", category: "media-post-queue")
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var isRetrying = false
    private var started = false
    private var lastPathSatisfied: Bool?
    /// A post for chosen relays, signed but not confirmed by any of them yet.
    /// The next try sends the same event, so a relay that did take it (its OK
    /// was lost) doesn't get the note twice.
    private var signedForChosen: [String: NostrEvent] = [:]

    private init() {
        loadFromDisk()
    }

    // MARK: - Lifecycle

    /// Idempotent. Called at launch and on enqueue.
    func start() {
        guard !started else { retryAll(reason: "start"); return }
        started = true

        #if os(iOS)
        let activeName = UIApplication.didBecomeActiveNotification
        #else
        let activeName = NSApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(forName: activeName, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.retryAll(reason: "foreground") }
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let changed = self.lastPathSatisfied != satisfied
                self.lastPathSatisfied = satisfied
                if satisfied && changed { self.retryAll(reason: "network") }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.haven.media-post-queue.path"))

        updateTimer()
        retryAll(reason: "launch")
    }

    private func updateTimer() {
        if posts.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.retryAll(reason: "timer") }
            }
        }
    }

    // MARK: - Queue

    func enqueue(_ post: QueuedMediaPost) {
        posts.append(post)
        saveToDisk()
        log("queued post \(post.id.prefix(8)) with \(post.pendingMedia.count) attachment(s) waiting for an outside server")
        updateTimer()
        start()
    }

    /// The user asked: every post tries now, including ones that stopped.
    func sendNow() {
        for index in posts.indices {
            posts[index].resetForUserRetry()
            posts[index].pendingMedia.compactMap(\.sha256).forEach(BlossomRefusals.shared.clear(sha256:))
        }
        saveToDisk()
        retryAll(reason: "user")
    }

    func discard(id: String) {
        posts.removeAll { $0.id == id }
        signedForChosen[id] = nil
        saveToDisk()
        updateTimer()
        log("discarded waiting post \(id.prefix(8))")
    }

    /// Try every post whose wait is over once. Posts are sent one at a time,
    /// oldest first, so they reach relays in the order they were written.
    func retryAll(reason: String) {
        let now = Date()
        let due = MediaPostRetry.dueIDs(in: posts, at: now, activeAccount: ConfigService.shared.config.activeAccountNpub)
        guard !due.isEmpty, !isRetrying else { return }
        isRetrying = true
        Task { @MainActor in
            defer { isRetrying = false; updateTimer() }
            log("retrying \(due.count) of \(posts.count) waiting post(s) — \(reason)")
            for id in due {
                let sent = await attempt(id: id)
                // The servers are the same for every post; if the first could
                // not be hosted, the rest won't be either this round.
                if !sent { break }
            }
        }
    }

    /// One attempt at one post. Returns true when the round can go on to the
    /// next one: it was sent, or only its own chosen relays didn't take it.
    private func attempt(id: String) async -> Bool {
        guard var post = posts.first(where: { $0.id == id }) else { return true }

        let config = ConfigService.shared.config
        guard config.activeAccountNpub == post.accountNpub else {
            // Only reachable if the account changed mid-round; the rest of
            // the round belongs to the old account too, so stop it.
            log("waiting post \(id.prefix(8)) belongs to another account — holding it until that account is active")
            return false
        }

        post.attempts += 1
        post.lastAttempt = Date()
        post.dropHomeLinks()
        let blossom = BlossomService(configService: ConfigService.shared, nostrService: NostrService.shared)
        // Nothing to look the file up by. True: the posts behind it still go.
        if post.media.contains(where: { $0.url == nil && $0.sha256 == nil }) {
            stopForMissingFile(post)
            return true
        }

        for index in post.media.indices where post.media[index].url == nil {
            guard let sha256 = post.media[index].sha256 else { continue }
            // Discarded while the one before it uploaded: put nothing more up.
            guard isWaiting(id) else { return true }
            // The first try comes right after the composer's upload: a server
            // that just said no isn't sent the file again.
            if post.attempts > 1 { BlossomRefusals.shared.clear(sha256: sha256) }
            var fileGone = false
            guard let url = await blossom.hostLocalBlob(
                sha256: sha256,
                contentType: post.media[index].mimeType ?? "application/octet-stream",
                waitingSince: post.createdAt,
                onFileGone: { fileGone = true }
            ) else {
                if fileGone {
                    stopForMissingFile(post)
                    return true
                }
                // A home server's yes or no doesn't matter here: its link can't go in the post.
                let mirrors = PublicMediaLink.publicServers(ConfigService.shared.config.activeBlossomMirrors)
                post.record(BlossomRefusals.shared.justNow(sha256: sha256), from: mirrors)
                if post.refusedStatus != nil {
                    log("waiting post \(id.prefix(8)): every media server refused the file (\(ServerRefusal.answers(post.refusals ?? []))) — stopped, waiting for you", level: "WARN")
                } else if post.needsUser {
                    log("waiting post \(id.prefix(8)): stopped after \(post.attempts) tries — waiting for you", level: "WARN")
                } else {
                    let next = MediaPostRetry.delay(afterAttempts: post.attempts)
                    log("waiting post \(id.prefix(8)): try \(post.attempts) failed — next in \(Int(next / 60)) min")
                }
                // It gave up: take back "will try again by itself".
                if post.needsUser, let refusals = post.refusals, isWaiting(id) {
                    ErrorNotificationManager.shared.show(MediaUploadOutcomeMessage.notKept(refusals, triesAgain: false), whole: true)
                }
                update(post)
                return false
            }
            post.media[index].url = url.absoluteString
            post.refusals = nil
            // Persist each hosted URL at once, so a crash between two
            // attachments doesn't upload the first one again.
            update(post)
        }

        guard let (content, tags) = post.assembled() else {
            update(post)
            return false
        }

        // The uploads above can take a while; the account may have changed
        // since the check at the top, and the signer follows the active one.
        let owner = ConfigService.shared.config.ownerNpub
        let lockedNpub = PostingAccount.resolve(active: post.accountNpub, owner: owner)
        guard ConfigService.shared.config.activeAccountNpub == post.accountNpub else {
            log("waiting post \(id.prefix(8)): account changed during upload — holding it until that account is active")
            update(post)
            return false
        }
        let lockedHex = NostrService.shared.activeHexPubkey

        let nostr = NostrService.shared
        let route = PostRoute.decide(targetRelays: post.targetRelays)
        let outcome = await QueuedPostDelivery.run(isWaiting: { self.isWaiting(id) }, sign: {
            if let signed = self.signedForChosen[id] { return signed }
            return await nostr.mineAndSignEventAsync(
                kind: post.kind ?? 1, content: content, tags: tags, difficulty: post.powDifficulty
            )
        }, isRightAccount: { event in
            PostingAccount.signedAsLocked(
                lockedNpub: lockedNpub,
                lockedHex: lockedHex,
                activeNow: ConfigService.shared.config.activeAccountNpub,
                owner: owner,
                eventPubkey: event.pubkey
            )
        }, send: { event in
            let note = FeedNote(
                id: event.id,
                pubkey: event.pubkey,
                content: event.content,
                createdAt: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                tags: event.tags,
                kind: event.kind
            )
            switch route {
            case .normal:
                nostr.postEvent(event)
                FeedService.shared.addNote(note)
            case .only(let relays):
                self.signedForChosen[id] = event
                guard await StrictRelayPost.accepted(event, by: relays, nostrService: nostr) else { return false }
                self.signedForChosen[id] = nil
                RelaysFeedModel.shared.insertPosted(note)
                GroupsFeedModel.shared.insertPosted(note, relays: relays)
            }
            return true
        })

        switch outcome {
        case .discarded:
            log("waiting post \(id.prefix(8)): discarded while it was being sent — not sent")
            return true
        case .notSigned:
            log("waiting post \(id.prefix(8)): media is hosted but signing failed — will retry", level: "ERROR")
            update(post)
            return false
        case .wrongAccount:
            log("waiting post \(id.prefix(8)): account changed while signing — not sent, holding it", level: "ERROR")
            update(post)
            return false
        case .notTaken:
            log("waiting post \(id.prefix(8)): none of its chosen relays took it — holding it")
            update(post)
            return true
        case .sent:
            break
        }
        posts.removeAll { $0.id == id }
        saveToDisk()
        log("sent waiting post \(id.prefix(8)) after \(post.attempts) attempt(s)")
        ErrorNotificationManager.shared.show(
            "Your waiting post was sent.",
            icon: "checkmark.icloud.fill",
            style: .warning
        )
        return true
    }

    /// Still in the queue: not discarded since the send began.
    private func isWaiting(_ id: String) -> Bool { posts.contains { $0.id == id } }

    private func update(_ post: QueuedMediaPost) {
        guard let index = posts.firstIndex(where: { $0.id == post.id }) else { return }
        posts[index] = post
        saveToDisk()
    }

    /// Nothing left to upload: the post stays, stopped, and says why.
    private func stopForMissingFile(_ post: QueuedMediaPost) {
        var post = post
        post.fileGone = true
        log("waiting post \(post.id.prefix(8)): a file is no longer on this device — stopped, waiting for you", level: "WARN")
        update(post)
    }

    // MARK: - Disk

    private static var fileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let havenDir = appSupport.appendingPathComponent("Haven", isDirectory: true)
        try? FileManager.default.createDirectory(at: havenDir, withIntermediateDirectories: true)
        return havenDir.appendingPathComponent("queued-media-posts.json")
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: Self.fileURL) else { return }
        do {
            posts = try JSONDecoder().decode([QueuedMediaPost].self, from: data)
        } catch {
            // Never drop a user's post silently: keep the unreadable file aside.
            let aside = Self.fileURL.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: Self.fileURL, to: aside)
            log("could not read the waiting-post queue (\(error.localizedDescription)); kept it at \(aside.lastPathComponent)", level: "ERROR")
        }
    }

    private func saveToDisk() {
        do {
            let data = try JSONEncoder().encode(posts)
            try data.write(to: Self.fileURL, options: .atomic)
        } catch {
            log("could not save the waiting-post queue: \(error.localizedDescription)", level: "ERROR")
        }
    }

    private func log(_ message: String, level: String = "INFO") {
        logger.info("\(message, privacy: .public)")
        RelayProcessManager.shared.addLog("Waiting posts: " + message, level: level)
        print("Waiting posts: \(message)")
    }
}
