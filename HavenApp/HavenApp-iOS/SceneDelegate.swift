import UIKit
import SwiftUI
import BackgroundTasks
import Combine

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }

        // A widget tap can be what launched us. The UI is not up yet, so defer
        // the route until after the first render -- posting into an empty
        // NotificationCenter here would be dropped on the floor.
        if let context = connectionOptions.urlContexts.first {
            let url = context.url
            let opener = context.options.sourceApplication
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if MeshignSignIn.shared.handle(url, from: opener) { return }
                NVDeepLinkRouter.handle(url)
            }
        }

        // The engine starts here, before the first frame is drawn, so its
        // stores open while the UI draws (startup, Logen 2026-11-14: Vault
        // rows < 0.5 s). Only a window's scene connects here, so a background
        // launch (refresh/processing tasks start it themselves,
        // ensureRelayRunning) never does. Through RelayProcessManager, never
        // StartRelayC directly: it keeps isRunning/isBooting right.
        // ContentView.onAppear's start then finds it booting and does nothing.
        // "Start Vault Automatically" off: it stays off (VaultOffChoice).
        if ConfigService.shared.config.hasCompletedSetup,
           RelayProcessManager.shared.state == .idle,
           !RelayProcessManager.shared.isOffByChoice {
            RelayProcessManager.shared.startRelayAtLaunch(config: ConfigService.shared.config)
        }

        let window = UIWindow(windowScene: windowScene)
        
        let configService = ConfigService.shared
        let relayManager = RelayProcessManager.shared
        let nostrService = NostrService.shared
        let statsService = StatsService.shared
        
        let contentView = ContentView()
            .hashtagLinks()
            .environmentObject(configService)
            .environmentObject(relayManager)
            .environmentObject(nostrService)
            .environmentObject(statsService)
            .environmentObject(AppState.shared)
        
        window.overrideUserInterfaceStyle = AppAppearance.interfaceStyle
        let root = UIHostingController(rootView: contentView)
        // The page colour, not the system default: any gap the content leaves
        // (a Stage Manager window's safe-area bands) would show up grey.
        root.view.backgroundColor = UIColor(Color.platformWindowBackground)
        window.rootViewController = root
        self.window = window
        window.makeKeyAndVisible()

        // In-app banners and the zap strike get a window of their own, above
        // the app's, so a sheet (a profile, a note, compose) can never cover them. It takes
        // no touches except on the banners themselves.
        let banners = BannerWindow(windowScene: windowScene)
        banners.windowLevel = .alert - 1
        banners.overrideUserInterfaceStyle = AppAppearance.interfaceStyle
        // The zap strike flies here too: drawn in the app's own window, a bolt
        // fired from a profile or a note sheet went off behind that sheet.
        let host = UIHostingController(rootView: ZStack {
            ZapFlightStage()
            AppBannerStack()
            ReactionTapbackLayer()
            TutorialStage { BannerHitRegions.frames["tutorial"] = $0 }
            ReturnPillLayer { BannerHitRegions.frames["returnPill"] = $0 }
            AccountSwitchFlashLayer()
        })
        // While the tapback bar waits for a tap, this window takes every
        // touch, so a tap anywhere else closes the bar instead of reaching
        // the post underneath.
        ReactionTapback.shared.onModalChange = { modal in
            BannerHitRegions.frames["tapback"] = modal ? CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6) : nil
        }
        host.view.backgroundColor = .clear
        banners.rootViewController = host
        banners.isHidden = false
        self.bannerWindow = banners

        // Edit on the post countdown pill reopens the composer here, over
        // whatever is on top. A FeedView can't do it: there is one per tab,
        // and none of them can present over a note or profile sheet.
        editRequestSubscription = PendingPostManager.shared.$editRequest
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in
                PendingPostManager.shared.editRequest = nil
                self?.presentComposer(for: request)
            }
    }

    var bannerWindow: UIWindow?
    private var editRequestSubscription: AnyCancellable?

    private func presentComposer(for request: PendingPostManager.EditRequest) {
        guard var top = window?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        weak var host: UIViewController?
        let composer = ComposeView(
            onDismiss: { host?.dismiss(animated: true) },
            replyTo: request.replyTo,
            quoteTo: request.quoteTo,
            initialContent: request.content,
            restoredDraftId: request.draftId,
            restoredMedia: request.media,
            targetRelays: request.targetRelays
        )
        .hashtagLinks()
        .environmentObject(ConfigService.shared)
        .environmentObject(RelayProcessManager.shared)
        .environmentObject(NostrService.shared)
        .environmentObject(StatsService.shared)
        .environmentObject(AppState.shared)
        let controller = UIHostingController(rootView: composer)
        host = controller
        // The composer that just posted may still be sliding away.
        if let leaving = top.presentedViewController, let coordinator = leaving.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak top] _ in
                top?.present(controller, animated: true)
            }
        } else {
            top.present(controller, animated: true)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Stop through the manager, never StopRelayC() directly:
        // 1. The process often survives a scene disconnect. A direct call left
        //    state/isRunning stale (.running), so the next scene connect could
        //    never restart the relay and the feed reconnected into a dead
        //    local socket (silent "feed never refreshes" until force-kill).
        // 2. A synchronous call blocked the main thread inside the Go runtime
        //    past iOS's 5s termination budget — the 0x8BADF00D watchdog kills.
        // stopRelay() runs the Go shutdown on a background queue and resets
        // state to .idle when done.
        // A scene discarded in the background (the process lives on for the
        // music player) still holds its wind-down task: end it once the stop
        // has finished, through the box, since this delegate is freed next.
        let windDown = self.windDown
        RelayProcessManager.shared.stopRelay {
            windDown.end()
        }
    }

    /// The open relay wind-down task. A box, not a plain id on the delegate:
    /// the expiry handler and the stop above hold the box, so the task is
    /// still ended after iOS discards this scene and frees its delegate.
    /// Before, the handler went through `[weak self]`, found nil, and the
    /// task was never ended: iOS kills an app whose task expires.
    @MainActor
    private final class WindDownTask {
        var id: UIBackgroundTaskIdentifier = .invalid

        /// Ends the task once; a second call (expiry after the stop, or the
        /// other way round) does nothing.
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    private let windDown = WindDownTask()

    /// Widget tap while the app is already running.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let context = URLContexts.first else { return }
        let url = context.url
        let opener = context.options.sourceApplication
        Task { @MainActor in
            // Meshign's sign-in answer (FIPS signer, spec §1.1-1.2).
            if MeshignSignIn.shared.handle(url, from: opener) { return }
            NVDeepLinkRouter.handle(url)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // End the background task if the user has returned to the app.
        endBackgroundTask()

        // Refresh what the widgets read. Rate limited inside the bridge, since
        // scene activation fires more often than the data meaningfully changes.
        Task { @MainActor in NVWidgetBridge.publish() }
        // A list another app clobbered while we were away (docs/LIST_WIPE_ALARM.md).
        Task { @MainActor in ListWipeWatcher.shared.appCameForward() }

        // Something was shared to Nostr Vault while it was in the background:
        // opening the app finishes the upload, notification tapped or not.
        // Claiming the inbox is atomic, so a notification tap that also routes
        // here cannot upload a file twice.
        if NVShareInbox.hasPending {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NVDeepLinkRouter.handle(NVDeepLink.shareInbox.url)
            }
        }
        // Same for the Share Portal (highlights, links, …): claim what the
        // extension queued and open its review card. Claiming is a move, so a
        // notification tap routing here too cannot act on a share twice.
        if NVShareQueue.shared?.hasPending == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NVDeepLinkRouter.handle(NVDeepLink.sharePortal.url)
            }
        }
        // The share sheet's "post as" list.
        Task { @MainActor in SharePortalAccounts.publish() }

        // Show the in-app banner (not a system push) for relay activity while visible.
        LocalNotificationService.shared.appInForeground = true

        // The user is here: this ends any absence, and the feed on screen counts
        // as seen, so the next "N new notes in your feed" starts from here.
        NotificationActivityLog.recordForeground()
        if let newest = FeedService.shared.notes.map(\.createdAt).max() {
            NotificationActivityLog.recordAnnouncedFeedNote(newest)
        }

        // Clear app badge and reset server-side badge counter
        Task { @MainActor in
            PushNotificationService.shared.clearBadge()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Back to system push notifications once the app leaves the foreground.
        LocalNotificationService.shared.appInForeground = false

        // The absence starts now — recorded on the way out as well as on the way
        // in, so a long session doesn't read as a long absence.
        NotificationActivityLog.recordForeground()
        if let newest = FeedService.shared.notes.map(\.createdAt).max() {
            NotificationActivityLog.recordAnnouncedFeedNote(newest)
        }

        // Publish on the way out too: this is the state the user will see on
        // the Home Screen a second from now, and it is the last chance to
        // capture it before the process is suspended.
        Task { @MainActor in NVWidgetBridge.publish(force: true) }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Back from the background (or just launched): what the relay catches
        // up on now is gathered into one bottom pill (ReturnPillManager).
        // Not on didBecomeActive: Control Center or an alert going away is
        // not a return.
        ReturnPillManager.shared.beginReturn()
        // Back on screen: the wind-down time is no longer needed, even if an
        // alert keeps the scene from reaching .active.
        endBackgroundTask()

        // Check the NIP-46 signer session survived the suspension; reconnect
        // only if it no longer answers.
        NIP46Service.shared.resumeAfterForeground()

        // Reconnect immediately — REQs go out from each socket's .connected
        // event, so a fixed "settle" delay only adds latency. The relay is
        // in-process and un-freezes the moment we foreground; if it is still
        // booting, FeedService's $isReadyForConnections observer re-runs the
        // reconcile once it's up (the feed must be unpaused before then,
        // which is why resumeFeed() is not gated on isRunning — the old
        // one-shot `guard isRunning` bail was a silent "feed never
        // refreshes until pull-to-refresh").
        NostrService.shared.resetConnections()
        RelayProcessManager.shared.enterForeground()
        NostrService.shared.enterForeground()
        SetAppForegroundC(1)
        // Mark that we handled foreground reconnection so ViewerView
        // doesn't redundantly call refreshAll() on its next onAppear.
        NostrService.shared.lastForegroundReconnectTime = Date()

        // Reconnect feed WebSocket connections killed during suspend.
        // Suspension kills sockets without flipping their state, so if the
        // background handler didn't get to pause the feed, cycle it to clear
        // zombie connections; resumeFeed() routes through the idempotent
        // reconciler which reconnects only what's missing.
        if !FeedService.shared.isPaused {
            FeedService.shared.pauseFeed()
        }
        FeedService.shared.resumeFeed()

        // Re-fetch the viewer (Relay tab) notes if the relay is up. If it
        // isn't yet, ViewerView refreshes on its own appear path.
        if RelayProcessManager.shared.isRunning {
            // What came in while away, straight from the store: the relay
            // port iOS closed during suspend doesn't matter (VaultDirectRead).
            NostrService.shared.readVaultFromStore()
            let config = ConfigService.shared.config
            var urls = [config.nostrURL, config.nostrURL + "/inbox"].compactMap { URL(string: $0) }
            // The slot as in effect (a deleted or moved Vault gives ""), the
            // same address the catch-up below uses (Tron must-fix 2 on #2511).
            let macURL = RelayConfiguration.macRelayURL(config: config)
            if !macURL.isEmpty, let macInbox = URL(string: macURL + "/inbox") {
                urls.append(macInbox)
            }
            // Only what is new since the newest event held (Logen 11-13): a
            // whole re-read made the Vault list rebuild row by row on return.
            let since = VaultActivity.refreshSince(newest: NostrService.shared.events.map(\.created_at).max(),
                                                   now: Int64(Date().timeIntervalSince1970))
            if !urls.isEmpty {
                NostrService.shared.fetchNotes(from: urls, since: since)
            }
        }

        // Rescan blossom directory for media that arrived while backgrounded
        NotificationCenter.default.post(name: .blossomDirectoryChanged, object: nil)

        // Refresh DM inbox to pick up messages received while backgrounded
        DMService.shared.refresh()


        // Sync DMs from external relays on foreground
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            DMService.shared.syncOnForeground()
        }

        // Returning to the app is a return from absence: with a Mac relay set,
        // ask the relay for a catch-up round (the Mac is one of its relays) that
        // may end in a "while you were away" summary.
        if !RelayConfiguration.macRelayURL(config: ConfigService.shared.config).isEmpty {
            RequestCatchUpC()
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        // The lane is off screen now: file the pills still up. Not on resign
        // active: Control Center, the app switcher or an alert leaves the
        // app on screen, and a pill being read there is not lost.
        RelayActivityNotificationManager.shared.hostLost()
        ReturnPillManager.shared.endReturn()

        // The NIP-46 signer session is deliberately kept: approving a request
        // means switching to the signer app, and disconnecting here killed the
        // request the moment the user left to approve it. Outstanding requests
        // hold a background task (NIP46Service.signerRequest).

        // Persist the current feed to disk so the next cold launch can restore
        // it instantly. Must run before pauseFeed() while notes are still in
        // memory; the encode + write happens off-main inside the background-task
        // window opened below.
        FeedService.shared.persistCurrentSnapshot()

        // Pause feed & reset viewer connections when entering background
        FeedService.shared.pauseFeed()
        NostrService.shared.resetConnections()

        // Stop turning relay output into log rows and UI updates, and stop the
        // profile-fetch timer, as the Mac does when its window goes
        // (App/AppDelegate.swift). iOS never called these, so a backgrounded
        // phone kept parsing every relay line and polling twice a second.
        RelayProcessManager.shared.enterBackground()
        NostrService.shared.enterBackground()
        // The relay stops the Popular tally's reaction/repost/zap firehose
        // while nobody can see it (haven-go app_foreground_cshared.go). Until
        // the app says so the relay counts as on screen; the Mac never does.
        SetAppForegroundC(0)

        // Request background execution time from iOS.
        // This gives ~30 seconds for the relay goroutines to finish in-flight work
        // (e.g. writing an event to BadgerDB) before the process is suspended.
        // End one still open first: a return that never reached .active
        // left it running, and iOS kills the app 30 s into this background
        // when an expired task is never ended (Tidy's 118 review, item 2).
        endBackgroundTask()
        let windDown = self.windDown
        windDown.id = UIApplication.shared.beginBackgroundTask(withName: "relay-wind-down") {
            // Expiry handler: iOS is about to suspend us. Wrap up, through
            // the box: this delegate may already be gone.
            windDown.end()
        }

        // Also schedule a BGProcessingTask so iOS can wake us later
        // (e.g. when plugged in and on Wi-Fi) for a longer relay window.
        AppDelegate.scheduleBackgroundProcessing()
    }

    // MARK: - Helpers

    private func endBackgroundTask() {
        windDown.end()
    }
}

/// A window that passes every touch through to the app below, except
/// touches that land on a banner.
final class BannerWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The hosting view answers for every point it covers, drawn or not, and
        // on iOS 26 it has no subviews to ask instead. Banners report their own
        // frames (`bannerHitRegion`); anywhere else the touch goes to the app.
        guard let hit = super.hitTest(point, with: event),
              BannerHitRegions.contains(point) else { return nil }
        return hit
    }
}

/// Where each banner is on screen, in BannerWindow coordinates.
@MainActor
enum BannerHitRegions {
    fileprivate static var frames: [String: CGRect] = [:]

    static func contains(_ point: CGPoint) -> Bool {
        frames.values.contains { $0.contains(point) }
    }
}

private extension View {
    /// Each pill this banner draws takes touches, and only the pill: the
    /// banner itself is as wide as the screen, and counted whole it took
    /// every touch in the band beside a pill (the first post's name).
    func bannerHitRegion(_ name: String) -> some View {
        environment(\.pillTouchArea) { id, frame in
            BannerHitRegions.frames["\(name)/\(id)"] = frame
        }
    }
}

/// Where the top button row of an open full-screen media viewer ends, in
/// window coordinates. The lane drops below it so a pill never sits over a
/// button there (an error pill stays until tapped).
@MainActor
final class PillLaneFloor: ObservableObject {
    static let shared = PillLaneFloor()
    @Published fileprivate(set) var y: CGFloat?
}

extension View {
    /// Keeps the pill lane below this view while it is on screen.
    func keepsPillLaneBelow() -> some View {
        onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
            PillLaneFloor.shared.y = $0
        }
        .onDisappear { PillLaneFloor.shared.y = nil }
    }
}

/// The pill lane (`docs/pills.md`), top-centred below the navigation bar:
/// the same list as the Mac's `PillLaneStack`, each banner reporting where
/// it is so the window takes taps on it and nowhere else.
struct AppBannerStack: View {
    @ObservedObject private var floor = PillLaneFloor.shared
    /// The top of the safe area, in window coordinates.
    @State private var safeTop: CGFloat = 0

    /// Below the navigation bar (44 pt on iPhone, 50 pt on iPad), not over
    /// its buttons; below a media viewer's button row while one is open.
    private var laneTop: CGFloat {
        let navBar: CGFloat = 4 + (UIDevice.current.userInterfaceIdiom == .pad ? 50 : 44)
        guard let y = floor.y else { return navBar }
        return max(navBar, y - safeTop)
    }

    var body: some View {
        VStack(spacing: 0) {
            ErrorNotificationBanner().bannerHitRegion("error")
            PostActionNotificationBanner().bannerHitRegion("postAction")
            ZapNotificationBanner().bannerHitRegion("zap")
            // Takes no taps, so no hit region.
            SignerWaitPill()
            FollowNotificationBanner().bannerHitRegion("follow")
            MediaUploadNotificationBanner().bannerHitRegion("upload")
            RelayActivityBanner().bannerHitRegion("relayActivity")
            // Feedback and ambient pills take no taps, so no hit region:
            // a touch on them reaches the app.
            ActionToastBanner()
            FilterNoteBanner()
            ImportRunningPill()
            Spacer(minLength: 0)
        }
        .padding(.top, PillStyle.gap)
        .padding(.top, laneTop)
        .animation(Motion.bannerIn, value: laneTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
            safeTop = $0
        }
    }
}
