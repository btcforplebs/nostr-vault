import SwiftUI

/// Your devices › This phone / This computer: the switches about this device
/// itself, each said once (§2.2). On a phone: keep everything, only on
/// Wi-Fi, and the spare-phone switch (was "Use this phone as an always-on
/// vault" and Mesh › "Mobile vault mode"). On a Mac: whether people may load
/// your public photos from it (was "Media over the Mesh").
/// Android twin: ThisDeviceSection in `ui/screens/devices/`.
struct ThisDeviceSection: View {
    @EnvironmentObject private var configService: ConfigService
    #if os(iOS)
    @ObservedObject private var mesh = FipsMeshService.shared

    /// Keep everything (multi-Mac rules §3): on unless turned off, and
    /// locked on for a spare phone.
    private var fullCopy: Binding<Bool> {
        Binding(
            get: { YourDevicesLogic.keepsFullCopy(isDesktop: false, mobileVault: mesh.kioskActive,
                                                  stored: configService.config.keepFullCopy) },
            set: { on in
                configService.config.keepFullCopy = on
                configService.save()
            }
        )
    }

    private var wifiOnly: Binding<Bool> {
        Binding(
            get: { configService.config.fullCopyWifiOnly != false },
            set: { on in
                configService.config.fullCopyWifiOnly = on
                configService.save()
            }
        )
    }

    var body: some View {
        Section {
            Toggle(isOn: fullCopy) {
                labeled("Keep everything on this phone",
                        mesh.kioskActive ? "A spare phone keeps everything."
                            : "Every photo and file from your other devices shows up here. Off: notes only, files when you open them.")
            }
            .disabled(YourDevicesLogic.fullCopyLocked(mobileVault: mesh.kioskActive))
            if fullCopy.wrappedValue {
                Toggle(isOn: wifiOnly) {
                    labeled("Only on Wi-Fi", "Catching up on files waits for Wi-Fi. What you add here always goes out right away.")
                }
            }
            Toggle(isOn: Binding(
                get: { mesh.kioskActive || mesh.starting },
                set: { on in on ? mesh.startKiosk() : mesh.stopKiosk() }
            )) {
                labeled("Use as a spare phone at home", "For an old phone on a charger. Keeps your posts and sends them on.")
            }
            if let until = mesh.pausedUntil, mesh.kioskActive {
                Text("Paused for others until \(until.formatted(date: .abbreviated, time: .shortened)). Your own devices still reach it.")
                    .font(.appCaption)
                    .foregroundColor(.orange)
            }
            if let error = mesh.lastError {
                Text(error)
                    .font(.appCaption)
                    .foregroundColor(.red)
            }
        } header: {
            Text("This phone")
        } footer: {
            // The iPhone's power notice; Android's is worded for the background (YourDevicesRules.POWER_NOTICE).
            Text("A spare phone keeps the screen on while Nostr Vault is open. Leaving the app pauses it; it starts again when you come back. People who aren't your devices can only read your public posts and photos.")
        }
        .tint(Color.havenPurple)
    }
    #else
    var body: some View {
        Section {
            MacMeshMediaSwitch()
        } header: {
            Text("This computer")
        } footer: {
            Text("This computer keeps everything. People who aren't your devices can read your public posts and photos from it, up to 1 MB/s, never your messages, and they can't change anything.")
        }
    }
    #endif

    private func labeled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.appBody)
            Text(detail)
                .font(.appCaption)
                .foregroundColor(.secondary)
        }
    }
}
