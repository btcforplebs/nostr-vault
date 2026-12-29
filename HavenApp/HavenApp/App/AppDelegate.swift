import SwiftUI
import UserNotifications
#if os(macOS)
import AppKit
import Combine
#endif

@MainActor
class AppDelegate: NSObject, ObservableObject {
    #if os(macOS)
    // Keep a reference to the window prevent it from being deallocated immediately
    private var welcomeWindow: NSWindow?

    // Focus observers are owned for the lifetime of the app, not of a window.
    private var focusResignObserver: NSObjectProtocol?
    private var focusActivateObserver: NSObjectProtocol?
    private var miniaturizeObserver: NSObjectProtocol?
    /// Set while a quit waits for a restore or backup to finish (QuitGuard).
    private var quitWhenIdle: AnyCancellable?
    /// When the owner's published relay list was last looked up, and the
    /// loop that looks it up again about once an hour (Logen 2026-11-23).
    private var relayListCheckedAt: Date?
    private var relayListRecheck: Task<Void, Never>?
    #endif

    #if os(macOS)
    /// Dock icon on or off (DockIcon) before any window or icon shows, so
    /// turning it off does not flash an icon in the Dock at launch.
    @MainActor
    func applicationWillFinishLaunching(_ notification: Notification) {
        DockIcon.apply()
    }

    /// A click on the Dock icon with no window open brings the main window
    /// back (or setup, before it is done), as the menu bar item does.
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        if ConfigService.shared.config.hasCompletedSetup {
            MacWindow.openMainFromAppKit()
        } else {
            openWelcomeWindow()
        }
        return false
    }
    #endif

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ignore SIGPIPE so broken pipe writes (e.g. from the Go relay's
        // stdout redirection) don't silently kill the process.
        signal(SIGPIPE, SIG_IGN)
        // Low data is known before the relay starts (NV 3.5 media engine E7).
        _ = LightMediaMode.shared
        // Saved picture shapes are read before the feed draws.
        _ = MediaShapes.shared
        // Settings › Appearance › Mode: dark unless picked otherwise.
        AppAppearance.apply()
        // Leftovers in tmp/ older than a day that no job holds (TempFileSweep).
        LaunchTempSweep.run()

        #if os(macOS)
        startFocusLifecycleObservers()

        // Without a delegate, a clicked notification only activates the app.
        // LocalNotificationService posts the same notifications on both
        // platforms, but only the iOS app delegate ever answered the tap, so on
        // macOS every one of them — DM, mention, zap, reaction, repost — landed
        // nowhere no matter what the receivers inside the window did.
        UNUserNotificationCenter.current().delegate = self

        // Watch sleep/wake so automatic recovery doesn't restart the relay
        // over connections that are merely re-establishing after wake.
        SleepWakeMonitor.shared.start()

        // Auto-Mirror runs when the app opens, not only from the Media tab.
        AutoMirrorOnOpen.start()

        // FIPS Node bindings are gone: drop any an older build kept. The
        // switch stays dark on this release (FipsNodeSwitch).
        FipsNodeSwitch.forgetOldBindings()
        FipsNodeSwitch.shared.start()
        // The one checked link to FIPS Node (signed hello every 30 s).
        #if os(macOS)
        FipsNodeLink.shared.start()
        NsiteHost.appOpened()
        #endif

        // A plaintext owner key in config.json is encrypted and scrubbed from
        // its copies, as on iOS. Less than iOS gets: the login keychain keeps
        // no ThisDeviceOnly class and has no access groups, and it travels
        // in Time Machine and Migration Assistant, so the Mac gains an
        // encrypted key with its password in the keychain, not device binding.
        ConfigService.shared.secureOwnerKeyAtRest()
        // Open the signing key once, off the main thread (SigningKeyCache).
        ConfigService.shared.warmActiveSigningKey()
        RelayProcessManager.shared.appendLaunchLine("Keychain: \(CredentialStore.locationReport())",
                                                    in: ConfigService.shared.relayDataDir)
        RelayProcessManager.shared.startupMark("app launch")

        // The mesh copy v2: resume a cut copy, catch up with linked devices,
        // hand files over. Before setup too, as on iOS: a Mac that was just
        // set up did none of it until the app was opened again.
        Task { @MainActor in MeshCopyV2Service.shared.startWatching() }

        // Check if setup is complete
        if !ConfigService.shared.config.hasCompletedSetup {
            openWelcomeWindow()
        } else {
            // Reads the answer only. An undecided prompt waits for the main
            // window (NotificationAsk), never before it.
            PushNotificationService.shared.refreshAnswer()

            // Run in background: the window's services are never started.
            BackgroundMode.shared.applyAtLaunch()

            // Auto-start relay right away (it used to wait a fixed 1 s; the Go
            // runtime is ready once the app is, and its stores open while
            // the window draws).
            Task { @MainActor in
                // Posts waiting for an outside media server. Started before the
                // relay guards so a queued post is never stranded by a setting.
                MediaPostQueue.shared.start()
                // Groups run from launch, not from the window: a Mac in Run in
                // background (or menu bar only) still gets group alerts and the
                // unread dot. The window's own call stays and is a no-op redial.
                GroupService.shared.start()
                // Starts, or quietly finishes, the Fill your vault guide once the
                // follow list is known.
                // Draws in the window only; it starts with the window in
                // background mode (BackgroundMode.mainWindowOpened).
                if BackgroundMode.shared.runsWindowServices {
                    FillYourVaultCoordinator.shared.start()
                }
                // The Mac's mesh engine, if its switch is on: My Devices reach
                // the relay port through it, and the relay starts just after.
                MacFipsMeshService.shared.sync()
                // Nearby (AWDL), if its switch is on: follows the mesh engine.
                NearbyLink.shared.startIfWanted()
                // Only the relay start depends on the switch. The steps below
                // it used to sit behind these guards too, so with auto-start
                // off (or the relay already running) the signer never
                // connected and the lists were never adopted that session.
                if ConfigService.shared.config.autoStartRelay,
                   RelayProcessManager.shared.state == .idle {
                    RelayProcessManager.shared.startRelay(config: ConfigService.shared.config)
                }

                if ConfigService.shared.config.activeSigningMode() == "nip46" {
                    NIP46Service.shared.connectFromConfig()
                }

                // Takes a DM inbox list (kind 10050) saved on another
                // device. Never publishes: only Save in Settings > Relays does.
                try? await Task.sleep(for: .seconds(5))
                await NostrService.shared.adoptPublishedDMRelayList()
                // The owner's own relay list (kind 10002) becomes the read
                // and write relays, unless relays were edited here since.
                self.relayListCheckedAt = Date()
                await NostrService.shared.adoptPublishedRelayList()
                // And again about once an hour, so an edit on another device
                // arrives without a relaunch. Newest created_at still wins:
                // an edit here is kept over an older published copy.
                self.startRelayListRecheck()
                // Media servers set in another app (kind 10063) become
                // upload servers here too.
                Task { await NostrService.shared.syncOwnerServerList() }

                // Start profile picture prefetch service (runs once per day on Wi-Fi)
                try? await Task.sleep(for: .seconds(5))
                // Pictures for the window. Not fetched for a vault that runs
                // in the background.
                if !BackgroundMode.shared.isOn {
                    ProfilePicturePrefetchService.shared.start()
                }
            }
        }
        #endif
    }

    #if os(macOS)
    // MARK: - Relay list recheck

    /// Looks up the owner's published relay list every few minutes once it is
    /// `HavenConfig.relayListRecheckInterval` since the last lookup. Never
    /// publishes; `adoptPublishedRelayList` keeps a newer edit made here.
    private func startRelayListRecheck() {
        guard relayListRecheck == nil else { return }
        relayListRecheck = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5 * 60))
                self?.recheckRelayListIfDue()
            }
        }
    }

    private func recheckRelayListIfDue() {
        // Before the launch lookup ran (relayListCheckedAt nil) the launch
        // task owns the first one.
        guard let last = relayListCheckedAt,
              HavenConfig.relayListRecheckDue(lastCheck: last),
              ConfigService.shared.config.hasCompletedSetup else { return }
        relayListCheckedAt = Date()
        Task { await NostrService.shared.adoptPublishedRelayList() }
    }

    // MARK: - Focus lifecycle

    /// Pause and resume background work when the app loses and regains focus.
    ///
    /// This used to live in `MenuBarView`, which was mounted both as the menu
    /// bar dropdown and as the window. Splitting those two surfaces left
    /// `MenuBarView` mounted only by the window scene — so an app launched to
    /// the menu bar and never opened had no owner for any of it, and the feed,
    /// the external relay sync, log parsing and profile fetching all kept
    /// running while the user was in another application. That is the ordinary
    /// case for a menu bar app, and it is precisely the case a view-scoped
    /// observer cannot cover.
    ///
    /// The app delegate outlives every window, so the ownership belongs here.
    private func startFocusLifecycleObservers() {
        let center = NotificationCenter.default

        focusResignObserver = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                // The absence starts now — same bookkeeping as iOS.
                NotificationActivityLog.recordForeground()
                // The lane is off screen now: file the pills still up.
                RelayActivityNotificationManager.shared.hostLost()
                ReturnPillManager.shared.endReturn()
                // Pause the feed to reduce background CPU/memory from relay
                // traffic and note accumulation.
                FeedService.shared.pauseFeed()
                // Stop external relay traffic and event injection — reduces log
                // volume, CPU, and prevents pipe backpressure from Go stdout.
                NetworkSyncService.shared.stop()
                // Stop log parsing into UI entries, pause the profile-fetch
                // timer, halt the LogStore publishing timer.
                RelayProcessManager.shared.enterBackground()
                NostrService.shared.enterBackground()
            }
        }

        focusActivateObserver = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Ends any absence for the catch-up summary (NotificationPolicy).
                NotificationActivityLog.recordForeground()
                // What the relay catches up on now is gathered into one pill
                // beside the sidebar's Vault row (ReturnPillManager).
                ReturnPillManager.shared.beginReturn()
                // A list another app clobbered while we were away (docs/LIST_WIPE_ALARM.md).
                ListWipeWatcher.shared.appCameForward()
                // A Mac asleep for hours catches up on the relay list now.
                self?.recheckRelayListIfDue()
                NetworkSyncService.shared.start()
                // Run in background with the window closed: opening the menu
                // bar panel makes the app active, and must not bring the
                // feed, log rows or profile fetching back with it.
                guard BackgroundMode.shared.runsWindowServices else { return }
                FeedService.shared.resumeFeed()
                RelayProcessManager.shared.enterForeground()
                NostrService.shared.enterForeground()
            }
        }

        // A window sent to the Dock stays mounted, so its pills would keep
        // drawing unseen and pass as read.
        miniaturizeObserver = center.addObserver(
            forName: NSWindow.didMiniaturizeNotification,
            object: nil,
            queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, MacWindow.isMainWindow(window) else { return }
                RelayActivityNotificationManager.shared.hostLost()
            }
        }
    }

    #if os(macOS)
    /// A restore or backup holds the databases until it ends; quitting in the
    /// middle used to leave a half-restored vault or a cut-short backup. Ask
    /// first, and quit by itself once the job is done (QuitGuard).
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let relay = RelayProcessManager.shared
        guard case let .ask(title, detail) = QuitGuard.decision(busyJob: relay.busyJob?.rawValue) else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: QuitGuard.quitWhenDone)
        alert.addButton(withTitle: QuitGuard.dontQuit)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        // The job may have ended while the alert was up.
        guard QuitGuard.decision(busyJob: relay.busyJob?.rawValue) != .quitNow else { return .terminateNow }
        armQuitWhenIdle()
        return .terminateLater
    }

    /// Quits once QuitGuard would let it (an import does not hold a quit).
    /// @Published fires in willSet and the hop to main lands a turn later, so a
    /// restore or backup queued behind the first one can already have taken
    /// busyJob by then: check again, and keep waiting if it has.
    @MainActor
    private func armQuitWhenIdle() {
        let relay = RelayProcessManager.shared
        quitWhenIdle = relay.$busyJob
            .first { QuitGuard.decision(busyJob: $0?.rawValue) == .quitNow }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.quitWhenIdle = nil
                if QuitGuard.decision(busyJob: relay.busyJob?.rawValue) != .quitNow {
                    self.armQuitWhenIdle()
                } else {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
    }
    #endif

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        print("Application terminating, stopping relay...")
        #endif

        // Persist the current feed so the next cold launch restores it instantly.
        // The encode + write runs off-main; the relay-stop semaphore wait below
        // gives it time to flush before the process exits.
        FeedService.shared.persistCurrentSnapshot()

        // Stop background services before relay shutdown
        NetworkSyncService.shared.stop()
        NIP46Service.shared.disconnect()

        // Stop the relay directly, bypassing the serialized lifecycle chain —
        // termination must not wait behind a queued backup or restart. The Go
        // side's lifecycle mutex makes a direct StopRelayC safe even against
        // an in-flight operation, and stopping an already-stopped relay is a
        // no-op. We block briefly so the process doesn't exit before the Go
        // side has flushed and closed the databases.
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            StopRelayC()
            semaphore.signal()
        }
        // Wait up to 5 seconds for a clean shutdown; if it takes longer the
        // OS will SIGKILL us anyway.
        _ = semaphore.wait(timeout: .now() + 5.0)
    }
    
    func openWelcomeWindow() {
        // Closed or minimised, setup is still where they left it: a second
        // one would start over and make another key.
        if let welcomeWindow {
            if welcomeWindow.isMiniaturized { welcomeWindow.deminiaturize(nil) }
            welcomeWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // Create the window
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 700),
            styleMask: [.titled, .closable, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        
        window.center()
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .windowBackgroundColor
        
        // Prepare the content view with shared environment objects
        let contentView = SetupWizardView { [weak self, weak window] in
            // On complete:
            #if DEBUG
            print("Setup complete, starting relay from AppDelegate...")
            #endif
            Task { @MainActor in
                RelayProcessManager.shared.startRelay(config: ConfigService.shared.config)
            }
            window?.close()
            self?.welcomeWindow = nil
        }
        .environmentObject(ConfigService.shared)
        .environmentObject(RelayProcessManager.shared)
        .environmentObject(NostrService.shared)
        .environmentObject(StatsService.shared)
        .frame(minWidth: 500, minHeight: 650)
        
        window.contentView = NSHostingView(rootView: contentView)
        
        // Show the window
        window.makeKeyAndOrderFront(nil)
        window.level = .normal // Standard window level
        NSApp.activate(ignoringOtherApps: true)
        
        self.welcomeWindow = window
    }
    #endif
}

#if os(macOS)
extension AppDelegate: NSApplicationDelegate {
    /// `nostrvault://` and `nostr:` links (MacURLHandler).
    func application(_ application: NSApplication, open urls: [URL]) {
        MacURLHandler.open(urls)
    }
}

// MARK: - Notification taps (macOS)

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// macOS suppresses notifications for the frontmost app unless the delegate
    /// asks for them. While the main window is up the alert shows as a pill
    /// in its lane instead (PillLaneStack); with no window it banners, since
    /// nothing else would show it. See `LocalNotificationService.presentation(of:)`.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        Task { @MainActor in
            completionHandler(LocalNotificationService.shared.presentation(of: content))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        guard let type = userInfo["notif_type"] as? String,
              let id = userInfo["notif_id"] as? String else {
            completionHandler()
            return
        }
        let npub = userInfo["notif_npub"] as? String
        // Passed on as iOS does: a group alert names its group here, and
        // without it the tap fell back to the inbox.
        var carried: [String: String] = [:]
        for case let (key as String, value as String) in userInfo { carried[key] = value }
        Task { @MainActor in
            AppDelegate.deliverNotificationTap(type: type, id: id, npub: npub, carried: carried)
        }
        completionHandler()
    }

    /// Routes a tapped notification into the main window.
    ///
    /// Every receiver of the `.havenOpen*` routes lives in that window's view
    /// tree, and a menu bar app is usually running with no window open — so
    /// posting unconditionally is how a click does nothing. When the tree is
    /// mounted the post reaches it; when it is not, the route is parked and the
    /// window replays it as it mounts.
    @MainActor
    static func deliverNotificationTap(type: String, id: String, npub: String?,
                                       carried: [String: String] = [:]) {
        if MacWindow.isMainWindowMounted {
            MacWindow.openMainFromAppKit()
            LocalNotificationService.navigate(type: type, id: id, npub: npub, carried: carried)
        } else {
            MacWindow.pendingRoute = MacWindow.NotificationRoute(type: type, id: id, npub: npub,
                                                                 carried: carried)
            MacWindow.openMainFromAppKit()
            // Safety net for a stale `isMainWindowMounted == false`. That flag
            // is view-tree bookkeeping kept by onAppear/onDisappear, so a
            // window that is really on screen but recorded as gone would park a
            // route nothing ever consumes — the exact silent failure this
            // method exists to remove. Consuming is what makes the two paths
            // safe together: whichever gets there first clears the route, so a
            // tap cannot be handled twice. The mounted check is deliberately
            // before the consume — if the window genuinely has not mounted yet,
            // the route stays parked for `onAppear` instead of being dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated {
                    guard MacWindow.isMainWindowMounted,
                          let route = MacWindow.consumePendingRoute() else { return }
                    LocalNotificationService.navigate(type: route.type, id: route.id, npub: route.npub,
                                                     carried: route.carried)
                }
            }
        }
    }
}
#endif
