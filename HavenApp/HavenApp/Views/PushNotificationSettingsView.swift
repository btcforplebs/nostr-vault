import AVFoundation
import SwiftUI

struct PushNotificationSettingsView: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var nostrService = NostrService.shared
    @ObservedObject private var push = PushNotificationService.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $configService.config.enablePushNotifications) {
                    Text("Notifications").settingInfo(.notifyEnable)
                }
                    .onChange(of: configService.config.enablePushNotifications) { _, enabled in
                        configService.save()
                        if enabled {
                            PushNotificationService.shared.requestPermissionAndRegister()
                        }
                    }
                if configService.config.enablePushNotifications && push.isDenied {
                    Text("Notifications for Nostr Vault are off in your device's settings, so none will show.")
                        .foregroundColor(.orange)
                    if let url = PushNotificationService.systemSettingsURL {
                        Button("Open Settings") { PlatformURL.open(url) }
                    }
                }
            }

            if configService.config.enablePushNotifications {
                Section {
                    Toggle(isOn: $configService.config.enableFeedNotifications) {
                        Text("New Notes in Your Feed").settingInfo(.notifyFeedNotes)
                    }
                        .onChange(of: configService.config.enableFeedNotifications) { _, _ in
                            configService.save()
                        }
                }

                NotificationSoundSection()

                Section {
                    Toggle("Show message text", isOn: $configService.config.showDMTextInNotifications)
                        .onChange(of: configService.config.showDMTextInNotifications) { _, _ in
                            configService.save()
                        }
                } footer: {
                    Text("Off: a message notification shows who it is from, not what it says.")
                }

                if configService.allAccountNpubs.count > 1 {
                    Section {
                        Toggle("Notify me when my own accounts tag each other", isOn: $configService.config.notifyOwnAccountTags)
                            .onChange(of: configService.config.notifyOwnAccountTags) { _, _ in
                                configService.save()
                            }
                    } footer: {
                        Text("Off: when one of your accounts tags another, nothing lands in the Vault and no alert plays.")
                    }
                }

                ForEach(configService.allAccountNpubs, id: \.self) { npub in
                    AccountNotificationSection(npub: npub)
                }
            }

            Section {} // spacer for tab bar
        }
        .onAppear { push.refreshDenied() }
        // Back from the system's settings.
        .onChange(of: scenePhase) { _, phase in if phase == .active { push.refreshDenied() } }
        .warmFormBackground()
        .padding(.bottom, 60)
    }
}

struct NotificationSoundSection: View {
    @EnvironmentObject var configService: ConfigService
    @State private var previewPlayer: AVAudioPlayer?

    private var selectedSound: NotificationSound {
        NotificationSound(rawValue: configService.config.notificationSoundName) ?? .defaultSound
    }

    var body: some View {
        Section {
            Picker("Sound", selection: Binding(
                get: { selectedSound },
                set: { newSound in
                    configService.config.notificationSoundName = newSound.rawValue
                    configService.save()
                    preview(newSound)
                }
            )) {
                ForEach(NotificationSound.allCases) { sound in
                    Text(sound.displayName).tag(sound)
                }
            }
        } header: {
            Text("Sound")
        }
    }

    private func preview(_ sound: NotificationSound) {
        guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "mp3") else { return }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            previewPlayer = player // retain until playback finishes
            player.play()
        } catch {
            // Best-effort preview — a failed play shouldn't block picking the sound.
        }
    }
}

struct AccountNotificationSection: View {
    let npub: String
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var nostrService = NostrService.shared

    private var prefs: Binding<NotificationPreferences> {
        Binding(
            get: {
                configService.config.notificationPrefsPerAccount[npub] ?? NotificationPreferences()
            },
            set: { newValue in
                PushNotificationService.shared.updatePreferences(newValue, forAccount: npub)
            }
        )
    }

    private var displayName: String {
        let hex = Bech32.decode(npub)?.hexString ?? ""
        let profile = nostrService.profiles[hex]
        return profile?.bestName ?? String(npub.prefix(12)) + "..."
    }

    private var isOwner: Bool {
        npub == configService.config.ownerNpub
    }

    var body: some View {
        Section {
            Toggle("Mentions", isOn: prefs.mentions)
            Toggle("Replies", isOn: prefs.replies)
            Toggle("Direct Messages", isOn: prefs.dms)
            Toggle("Zaps", isOn: prefs.zaps)
            if !configService.config.zapsOnlyMode {
                Toggle("Reactions", isOn: prefs.reactions)
            }
            Toggle("Reposts", isOn: prefs.reposts)
            Toggle("New Followers", isOn: prefs.follows)
        } header: {
            HStack(spacing: 8) {
                let hex = Bech32.decode(npub)?.hexString ?? ""
                let profile = nostrService.profiles[hex]
                AvatarView(url: profile?.pictureURL, pubkey: hex, size: 20)
                Text(displayName)
                    .settingInfo(.notifyPerAccount)
                if isOwner {
                    Text("Owner")
                        .font(.appCaption2)
                        .fontWeight(.bold)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}
