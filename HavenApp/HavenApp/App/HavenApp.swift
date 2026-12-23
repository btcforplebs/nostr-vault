import SwiftUI

@main
struct HavenApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #else
    @UIApplicationDelegateAdaptor(iOSAppDelegate.self) var appDelegate
    #endif

    // The scene body reads only `configService` (hasCompletedSetup), so only
    // it is observed here. The rest are handed down, and the views that use
    // them observe them. Observing them here re-ran this body on every change
    // they publish, and each run redrew the menu bar icon (NSStatusItem
    // replicants, auto layout) and rebuilt the menus: ~4 s of main thread in
    // the first 20 s of a launch catching up on events (Mac perf 2026-12-09).
    @StateObject private var configService = ConfigService.shared
    private let relayManager = RelayProcessManager.shared
    private let nostrService = NostrService.shared
    private let statsService = StatsService.shared
    private let draftService = DraftService.shared
    /// The built-in wallet's Vault copy: restore on login, publish after changes.
    private let cashuVaultSyncer = CashuVaultSyncer.shared

    var body: some Scene {
        #if os(macOS)
        MenuBarExtra {
            MenuBarContent(configService: configService, relayManager: relayManager)
                .environmentObject(configService)
                .environmentObject(relayManager)
                .environmentObject(nostrService)
                .environmentObject(statsService)
                .preferredColorScheme(AppAppearance.colorScheme)
        } label: {
            MenuBarIconLabel()
        }
        .menuBarExtraStyle(.window)

        // Window for Setup / Welcome
        Window("Nostr Vault Setup", id: "setup") {
            SetupWizardView {
                // On complete, we can dismiss this window.
                // However, we can't easily dismiss from here without a binding or environment.
                // We'll handle dismissal within SetupWizardView or a wrapper.
                // For now, let's just ensure the config is updated which updates the menu bar.
                Task { @MainActor in
                    relayManager.startRelay(config: configService.config)
                    // The view inside will handle closing itself
                }
            }
            .ownerKeyNotSavedAlert()
            .environmentObject(configService)
            .environmentObject(relayManager)
            .environmentObject(nostrService)
            .environmentObject(statsService)
            .preferredColorScheme(AppAppearance.colorScheme)
            .frame(minWidth: 500, minHeight: 650)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 600, height: 700)
        .defaultPosition(.center)

        Settings {
            SettingsView()
                .environmentObject(configService)
                .environmentObject(relayManager)
                .environmentObject(nostrService)
                .environmentObject(statsService)
                .preferredColorScheme(AppAppearance.colorScheme)
        }

        Window("Nostr Vault", id: "viewer-window") {
            MacWindowOpenGate {
                MenuBarView(configService: configService, relayManager: relayManager, isPoppedOut: true)
            }
                // The notification prompt comes with the main window, not before it.
                .onAppear { PushNotificationService.shared.askWhenIn() }
                // Accounts a later copy or catch-up brought over: asked, never added unasked.
                .copyAccountsAsk(enabled: configService.config.hasCompletedSetup)
                // The keychain refused the owner's key (ConfigService+PlainOwnerKey).
                .ownerKeyNotSavedAlert()
                // A group link (MacURLHandler): the group's preview over the window.
                .groupPreviewPresenter()
                .environmentObject(configService)
                .environmentObject(relayManager)
                .environmentObject(nostrService)
                .environmentObject(statsService)
                .preferredColorScheme(AppAppearance.colorScheme)
                // Small enough for a 13" MacBook Air (about 919 pt usable at
                // the default 1470x956); the content scrolls below this.
                .frame(minWidth: 800, minHeight: 640)
        }
        // Wide enough for the rail, a reading column and Your Space on first open.
        .defaultSize(width: 1240, height: 860)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { MacAppCommands() }
        #else
        WindowGroup {
            MenuBarContent(configService: configService, relayManager: relayManager)
                .environmentObject(configService)
                .environmentObject(relayManager)
                .environmentObject(nostrService)
                .environmentObject(statsService)
                .preferredColorScheme(AppAppearance.colorScheme)
        }
        #endif
    }
}

// Helper view to handle menu bar content
struct MenuBarContent: View {
    @ObservedObject var configService: ConfigService
    @ObservedObject var relayManager: RelayProcessManager
    @Environment(\.openWindow) var openWindow

    @State private var isVisible = false
    
    var body: some View {
        ZStack {
            // Main Content layer
            Group {
                if !configService.config.hasCompletedSetup {
                    VStack(spacing: 24) {
                        Image(systemName: "server.rack")
                            .font(.appSystem(size: 56, weight: .light))
                            .foregroundColor(.accentText)
                            .offset(y: isVisible ? 0 : Motion.away(20))
                            .opacity(isVisible ? 1 : 0)
                            .animation(Motion.entrance(Motion.panel, after: 0.1), value: isVisible)
                        
                        VStack(spacing: 8) {
                            Text("Welcome to Nostr Vault")
                                .font(.system(.title2, design: .rounded).bold())
                                .offset(y: isVisible ? 0 : Motion.away(15))
                                .opacity(isVisible ? 1 : 0)
                                .animation(Motion.entrance(Motion.panel, after: 0.2), value: isVisible)
                            
                            Text("Please complete the setup to start your relay.")
                                .font(.appSubheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                                .offset(y: isVisible ? 0 : Motion.away(10))
                                .opacity(isVisible ? 1 : 0)
                                .animation(Motion.entrance(Motion.panel, after: 0.3), value: isVisible)
                        }
                        
                        Button("Start Setup") {
                            openWindow(id: "setup")
                            #if os(macOS)
                            NSApp.activate(ignoringOtherApps: true)
                            #endif
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.havenPurple)
                        .controlSize(.large)
                        .scaleEffect(isVisible ? 1 : Motion.scale(0.9))
                        .opacity(isVisible ? 1 : 0)
                        .animation(Motion.entrance(Motion.panel, after: 0.4), value: isVisible)
                        .padding(.top, 8)
                        
                        Button("Quit") {
                            #if os(macOS)
                            NSApp.terminate(nil)
                            #endif
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .font(.appCaption)
                        .opacity(isVisible ? 1 : 0)
                        .animation(Motion.entrance(Motion.fade, after: 0.6), value: isVisible)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)
                    .onAppear {
                        isVisible = true
                    }
                } else {
                    // macOS gets the status panel; the full app lives in the
                    // "viewer-window" scene. iOS still renders MenuBarView, which
                    // is its real UI.
                    #if os(macOS)
                    // Opening the panel starts nothing. The app delegate owns
                    // the launch start and honours "Start Vault Automatically";
                    // the panel used to start the relay on every open while it
                    // was idle, so the switch did nothing and Stop lasted only
                    // until the next click on the icon.
                    MenuBarStatusView(configService: configService, relayManager: relayManager)
                    #else
                    MenuBarView(configService: configService, relayManager: relayManager)
                        .onAppear {
                            // Auto-start relay if setup is done and we are idle
                            if configService.config.hasCompletedSetup && relayManager.state == .idle {
                                #if DEBUG
                                print("Auto-starting relay on launch...")
                                #endif
                                relayManager.startRelay(config: configService.config)
                            }
                            // Auto-connect NIP-46 remote signer if configured
                            if configService.config.hasCompletedSetup && configService.config.activeSigningMode() == "nip46" {
                                NIP46Service.shared.connectFromConfig()
                            }
                        }
                    #endif
                }
            }
            .disabled(relayManager.showProcessKillAlert)

            // Custom Error Overlay
            if relayManager.showProcessKillAlert {
                Color.surface0
                    .ignoresSafeArea()
                    .onTapGesture { }

                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.appSystem(size: 48))
                        .foregroundColor(.orange)

                    VStack(spacing: 6) {
                        Text(String(localized: "relay.error.processKill.title"))
                            .font(.appTitle2.bold())
                            .foregroundColor(.ink)

                        Text(String(localized: "relay.error.processKill.message"))
                            .multilineTextAlignment(.center)
                            .foregroundColor(.ink.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Retry existed only in MenuBarView's copy of this dialog.
                    // Both dialogs used to render at once, and this one won the
                    // z-order — so the recovery action was drawn underneath the
                    // dialog that covered it. The surfaces no longer nest, so
                    // each needs its own complete copy.
                    Button(action: {
                        relayManager.showProcessKillAlert = false
                        relayManager.forceCleanAndRestart()
                    }) {
                        Text(String(localized: "relay.error.processKill.retry"))
                            .font(.appHeadline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(Color.orange)
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
                // Was a hard 400pt, which overflows the panel that hosts it.
                .frame(maxWidth: .infinity)
                .background(Color.surface0)
                .cornerRadius(16)
                .padding(12)
                .transition(Motion.travel(.scale.combined(with: .opacity)))
            }
        }
        #if os(macOS)
        // The panel sizes to its content. The old hard 480x640 is what let
        // window-sized content leak into a menu bar surface.
        .frame(width: 340)
        #endif
    }
}

