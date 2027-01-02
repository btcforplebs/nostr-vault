import UIKit
import BackgroundTasks
import UserNotifications

/// Background task identifiers — must also be declared in Info.plist under
/// BGTaskSchedulerPermittedIdentifiers.
private let kBGProcessingTaskID = "com.haven.relay.processing"

private let kBGRefreshTaskID = "com.haven.relay.refresh"

/// Queued notification action to replay once the UI is ready.
struct PendingNotificationAction {
    let eventId: String?
    let eventKind: Int
    let recipientPubkey: String?
}

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    /// When `true`, the app allows landscape orientation: a full-screen media
    /// viewer or live full screen is open (`LandscapeAllowance`).
    static var allowLandscape: Bool { LandscapeAllowance.isAllowed }

    /// Stores a pending notification action when the relay isn't ready yet.
    /// ContentView replays this once the relay is running and views are mounted.
    static var pendingAction: PendingNotificationAction?

    /// Dispatches a notification action immediately (posts NSNotification + triggers refresh).
    static func dispatchAction(_ action: PendingNotificationAction) {
        pendingAction = nil
        Task { @MainActor in
            // Switch to the correct account if the notification is for a different one
            if let recipientHex = action.recipientPubkey,
               !recipientHex.isEmpty,
               let hexData = Data(hexString: recipientHex),
               let npub = Bech32.encode(hrp: "npub", data: hexData) {
                let wasOther = recipientHex.lowercased() != ConfigService.shared.activeAccountHexPubkey.lowercased()
                ConfigService.shared.switchActiveAccount(to: npub)
                // Same "Switched to <name>" bubble as opening a Vault line.
                if wasOther { AccountSwitchFlash.shared.show(hex: recipientHex) }
            }

            switch action.eventKind {
            case 1059, 4:
                DMService.shared.refresh()
                NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
            case 1:
                NotificationCenter.default.post(name: .havenOpenRelayNotes, object: nil)
                if let id = action.eventId { RelayFocus.request(type: "mention", eventId: id) }
            case 7:
                NotificationCenter.default.post(name: .havenOpenRelayLikes, object: nil)
                if let id = action.eventId { RelayFocus.request(type: "reaction", eventId: id) }
            case 6, 16:
                NotificationCenter.default.post(name: .havenOpenRelayNotes, object: nil)
                if let id = action.eventId { RelayFocus.request(type: "repost", eventId: id) }
            case 9735:
                NotificationCenter.default.post(name: .havenOpenRelayZaps, object: nil)
                if let id = action.eventId { RelayFocus.request(type: "zap", eventId: id) }
            default:
                break
            }
        }
    }

    /// Keys at rest: the passwords and the FIPS mesh key into the app's own
    /// keychain group on ThisDeviceOnly, the NIP-46 client keys out of config.json (ConfigService
    /// moves them as it loads), and a plaintext owner key encrypted and
    /// scrubbed from config.json and its copies. Before the first unlock
    /// neither the keychain nor config.json can be read, so it waits for it.
    private func secureKeysAtRest(_ application: UIApplication) {
        guard application.isProtectedDataAvailable else {
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                if let token { NotificationCenter.default.removeObserver(token) }
                MainActor.assumeIsolated { self?.secureKeysAtRest(application) }
            }
            return
        }
        let moved = CredentialStore.migrateToThisDeviceOnly()
        ConfigService.shared.secureOwnerKeyAtRest()
        // Open the signing key once, off the main thread (SigningKeyCache).
        ConfigService.shared.warmActiveSigningKey()
        // Written straight into relay.log, the file pulled off a device: it
        // shows where the keys ended up without a probe app.
        RelayProcessManager.shared.appendLaunchLine(
            "Keychain: moved \(moved) item(s); \(CredentialStore.locationReport())",
            in: ConfigService.shared.relayDataDir)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Before anything can fetch: URLSession.shared refuses .fips hosts on iOS.
        FipsHostBlocker.install()
        // Low data is known before the relay starts (NV 3.5 media engine E7).
        _ = LightMediaMode.shared
        // Saved picture shapes are read before the feed draws.
        _ = MediaShapes.shared
        secureKeysAtRest(application)
        RelayProcessManager.shared.startupMark("app launch")
        // Leftovers in tmp/ older than a day that no job holds (TempFileSweep).
        LaunchTempSweep.run()
        // The engine starts when the window's scene connects
        // (SceneDelegate), not here: with scenes, applicationState is
        // .background in this handler on every launch, so a start gated on
        // it here never ran and the engine waited for the first frame.
        // Muted feed videos and sounds mix with the user's music instead of
        // stopping it. This lived in HavenApp/App/iOSAppDelegate.swift, which
        // no target compiles, so the session stayed .soloAmbient.
        AudioSessionManager.shared.enableMixingWithOthers()

        // Register the background processing task so the system can wake us
        // when conditions are right (charging + Wi-Fi).
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: kBGProcessingTaskID,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.handleBackgroundProcessingTask(processingTask)
        }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: kBGRefreshTaskID,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.handleAppRefreshTask(refreshTask)
        }

        // Set notification center delegate
        UNUserNotificationCenter.current().delegate = self

        Task { @MainActor in
            // Posts waiting for an outside media server from an earlier launch.
            MediaPostQueue.shared.start()
            // Starts, or quietly finishes, the Fill your feed guide once the
            // follow list is known. (HavenApp/App/iOSAppDelegate.swift is not
            // in the iOS target; this file is.)
            FillYourVaultCoordinator.shared.start()
            // Auto-Mirror runs when the app opens, not only from the Media tab.
            AutoMirrorOnOpen.start()
            // FIPS Node bindings are gone: drop any an older build kept. The
            // switch stays dark on this release (FipsNodeSwitch).
            FipsNodeSwitch.forgetOldBindings()
            FipsNodeSwitch.shared.start()
            // While this phone serves, FIPS Node's listen lets any mesh node
            // reach the fd port; haven-go admits paired devices only.
            FipsNodeListen.shared.start()
            // The built-in wallet's Vault copy: restore at launch, publish
            // after payments. (The Mac starts it from App/HavenApp.swift.)
            CashuVaultSyncer.start()
            // The mesh copy v2: resume a cut copy, catch up with linked
            // devices, keep copy-settings.json in step.
            MeshCopyV2Service.shared.startWatching()
            // Kiosk mode comes back on when the app does, if it was on.
            FipsMeshService.shared.resumeWhenActive()
            // Nearby (AWDL), if its switch is on: follows the mesh engine.
            NearbyLink.shared.startIfWanted()
            NsitePhoneHost.appOpened()
        }

        // The notification prompt never shows here, before any UI: an
        // undecided one waits until you're in with nothing else on screen
        // (NotificationAsk); an answered one is only read. First-time users
        // get it after setup. No remote/APNs registration: notifications are
        // generated on-device from the relay's NOTIFY markers.
        if ConfigService.shared.config.hasCompletedSetup {
            Task { @MainActor in
                PushNotificationService.shared.askWhenIn()
            }
            Self.scheduleAppRefresh()

            // Takes a DM inbox list (kind 10050) saved on another device.
            // Never publishes: only Save in Settings > Relays does.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                await NostrService.shared.adoptPublishedDMRelayList()
                // Media servers set in another app (kind 10063) become
                // upload servers here too.
                await NostrService.shared.syncOwnerServerList()
                // Profile pictures ahead of time, once a day on Wi-Fi. There
                // is no switch for it any more; before, the iOS start sat in
                // HavenApp/App/iOSAppDelegate.swift, which this target does
                // not build, so it never ran on iPhone or iPad.
                try? await Task.sleep(for: .seconds(5))
                ProfilePicturePrefetchService.shared.start()
            }
        }

        RelayProcessManager.shared.startupMark("launch handler done")
        return true
    }

    // MARK: - Orientation Lock

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if Self.allowLandscape {
            return [.portrait, .landscapeLeft, .landscapeRight]
        }
        return .portrait
    }

    // MARK: - Background App Refresh (no push server needed!)

    /// Tells the relay it is off screen before a background wake starts it.
    /// The relay takes itself to be on screen until told, so a wake that
    /// launched the app ran everything that only serves someone looking.
    /// Not when the app is already open; opening it during the wake says so
    /// (SceneDelegate.sceneWillEnterForeground).
    @MainActor
    private static func tellRelayOffScreen() {
        if UIApplication.shared.applicationState == .background { SetAppForegroundC(0) }
    }

    /// Starts the relay if a prior force-quit stopped it (SceneDelegate.sceneDidDisconnect
    /// calls stopRelay(), so a background wake after a full quit finds isRunning == false),
    /// then waits up to `maxBootWaitSeconds` for it to leave the booting state. Without this,
    /// the catch-up request below reaches no relay for the entire background window
    /// whenever the app wasn't just backgrounded but fully quit.
    private static func ensureRelayRunning(maxBootWaitSeconds: Int) async {
        // Off on purpose (Stop, or auto-start off): a wake never starts it.
        if !RelayProcessManager.shared.isRunning, !RelayProcessManager.shared.isOffByChoice {
            RelayProcessManager.shared.startRelay(config: ConfigService.shared.config)
        }
        var waited = 0
        while RelayProcessManager.shared.isBooting && waited < maxBootWaitSeconds {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waited += 1
        }
    }

    /// How long an app-refresh wake works, start to finish. iOS grants a
    /// BGAppRefreshTask about 30 s; running past that can get the process
    /// killed. This used to be up to 10 s of relay boot plus a flat 25 s.
    static let appRefreshBudgetSeconds: TimeInterval = 25

    static func handleAppRefreshTask(_ task: BGAppRefreshTask) {
        scheduleAppRefresh()

        let started = Date()
        let wake = BackgroundWakeCompletion(task)
        task.expirationHandler = {
            wake.complete(success: false)
        }

        wake.setWork(Task { @MainActor in
            tellRelayOffScreen()
            FeedService.shared.refresh()

            // Sync DMs from external relays: never a signer prompt with the
            // app closed (a bunker waits for the next foreground).
            DMService.shared.syncInBackground()
            // Group chats: redial the sockets the system dropped, so a
            // message since then raises its alert (LocalNotificationService+Groups).
            GroupService.shared.start()

            // With a Mac relay set, catch up from it (and the other relays):
            // new events land in the local relay and notify through the same
            // NOTIFY-marker pipeline as live events. A relay that was just
            // started runs this round on its own shortly after boot.
            await ensureRelayRunning(maxBootWaitSeconds: 10)
            guard !Task.isCancelled else { return }
            if !RelayConfiguration.macRelayURL(config: ConfigService.shared.config).isEmpty {
                RequestCatchUpC()
            }

            // The rest of the budget to connect to relays and receive events.
            let left = appRefreshBudgetSeconds - Date().timeIntervalSince(started)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            // Expired first: iOS has the task back, say nothing more.
            guard !Task.isCancelled else { return }
            announceFeedActivityIfWanted()
            wake.complete(success: true)
        })
    }

    /// Announces feed activity from a background wake — but only when the user
    /// asked for it, and only once per genuine absence.
    ///
    /// This wake fires as often as iOS grants it. It used to notify on every
    /// one, counting the growth of `FeedService.notes` over the 25-second window
    /// above (which counts backfilled older notes as news) and checking no
    /// preference at all — not even the master Notifications switch, which is
    /// why turning notifications off never stopped it.
    @MainActor
    private static func announceFeedActivityIfWanted() {
        let config = ConfigService.shared.config
        let dates = FeedService.shared.notes.map(\.createdAt)

        guard config.enablePushNotifications, config.enableFeedNotifications else { return }
        guard NotificationPolicy.shouldAnnounceAbsenceSummary(
            now: Date(),
            lastForegroundAt: NotificationActivityLog.lastForegroundAt,
            lastAnnouncedAt: NotificationActivityLog.lastFeedSummaryAt
        ) else { return }

        let newCount = NotificationPolicy.unannouncedFeedNoteCount(
            createdAt: dates,
            lastAnnouncedNoteAt: NotificationActivityLog.lastAnnouncedFeedNoteAt
        )
        guard newCount > 0 else { return }

        // Watermark forward only when the user is actually told: a wake that
        // stays silent must not consume the notes it stayed silent about.
        // Foregrounding the app moves it too (SceneDelegate) — those notes were
        // on screen.
        NotificationActivityLog.recordFeedSummary()
        if let newest = dates.max() { NotificationActivityLog.recordAnnouncedFeedNote(newest) }
        PushNotificationService.showFeedNotification(newCount: newCount)
    }

    static func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: kBGRefreshTaskID)
        // 15 minutes; an hour in Low data (NV 3.5 media engine E7).
        request.earliestBeginDate = Date(timeIntervalSinceNow: MediaPolicy.backgroundRefreshSeconds(lowData: LowDataNow.isOn))
        try? BGTaskScheduler.shared.submit(request)
    }


    // MARK: UISceneSession Lifecycle

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(
        _ application: UIApplication,
        didDiscardSceneSessions sceneSessions: Set<UISceneSession>
    ) {}

    // MARK: - Background Processing Task

    /// Called by BGTaskScheduler when the system grants background processing time
    /// (requires charging + Wi-Fi, so windows are typically longer and less frequent
    /// than BGAppRefreshTask — a good fit for the same relay-start + Mac-relay-sync
    /// work with more generous timing).
    private static func handleBackgroundProcessingTask(_ task: BGProcessingTask) {
        scheduleBackgroundProcessing()

        let wake = BackgroundWakeCompletion(task)
        task.expirationHandler = {
            wake.complete(success: false)
        }

        wake.setWork(Task { @MainActor in
            tellRelayOffScreen()
            await ensureRelayRunning(maxBootWaitSeconds: 20)
            guard !Task.isCancelled else { return }
            if !RelayConfiguration.macRelayURL(config: ConfigService.shared.config).isEmpty {
                RequestCatchUpC()
            }

            // More generous window than BGAppRefreshTask — this task only runs
            // when iOS grants a longer, less time-pressured slot.
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            wake.complete(success: true)
        })
    }

    /// Schedule the next BGProcessingTask request.
    static func scheduleBackgroundProcessing() {
        let request = BGProcessingTaskRequest(identifier: kBGProcessingTaskID)
        request.requiresNetworkConnectivity = true
        // On power only, and no sooner than 15 minutes out: on battery, a
        // 45 s relay window every minute or so kept the phone warm in a pocket.
        request.requiresExternalPower = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: MediaPolicy.backgroundRefreshSeconds(lowData: LowDataNow.isOn))
        try? BGTaskScheduler.shared.submit(request)
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// A notification arriving while the app is open never banners
    /// (`docs/pills.md`): it is listed in Notification Center, and the lane
    /// shows the relay's pill for it. See `LocalNotificationService.presentation(of:)`.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        Task { @MainActor in
            completionHandler(LocalNotificationService.shared.presentation(of: content))
        }
    }

    /// Handle notification tap
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            PushNotificationService.shared.clearBadge()
        }

        let userInfo = response.notification.request.content.userInfo

        // The share sheet's "ready to upload" notification. Routed through the
        // deep-link router so it lands exactly like nostrvault://shareinbox.
        // Delayed for a cold launch, when ContentView is not listening yet.
        if let link = userInfo["nv_deeplink"] as? String, let url = URL(string: link) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NVDeepLinkRouter.handle(url)
            }
            completionHandler()
            return
        }

        if let eventId = userInfo["event_id"] as? String,
           let eventKind = userInfo["event_kind"] as? Int {
            let recipientPubkey = userInfo["recipient_pubkey"] as? String
            let action = PendingNotificationAction(eventId: eventId, eventKind: eventKind, recipientPubkey: recipientPubkey)

            // If the relay is already running, dispatch immediately.
            // Otherwise queue for ContentView to replay when ready.
            if RelayProcessManager.shared.isRunning {
                Self.dispatchAction(action)
            } else {
                Self.pendingAction = action
            }
        } else if let notifType = userInfo["notif_type"] as? String,
                  let notifId = userInfo["notif_id"] as? String {
            // Tapped a relay NOTIFY-marker notification (LocalNotificationService).
            let notifNpub = userInfo["notif_npub"] as? String
            Task { @MainActor in
                LocalNotificationService.navigate(type: notifType, id: notifId, npub: notifNpub, carried: userInfo)
            }
        }

        completionHandler()
    }
}

/// One background wake (BGTask), completed exactly once: by its work or by
/// iOS's expiry, whichever comes first. Expiry also cancels the work, so it
/// stops instead of running on past the window and completing a second time.
/// The expiry handler may run off the main thread, hence the lock.
final class BackgroundWakeCompletion: @unchecked Sendable {
    private let task: BGTask
    private let lock = NSLock()
    private var done = false
    private var work: Task<Void, Never>?

    init(_ task: BGTask) { self.task = task }

    /// The work to cancel on expiry. Already expired: cancelled at once.
    func setWork(_ work: Task<Void, Never>) {
        lock.lock()
        let expired = done
        if !expired { self.work = work }
        lock.unlock()
        if expired { work.cancel() }
    }

    func complete(success: Bool) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let work = self.work
        self.work = nil
        lock.unlock()
        work?.cancel()
        task.setTaskCompleted(success: success)
    }
}
