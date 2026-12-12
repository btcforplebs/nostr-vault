import SwiftUI

/// A device's page › Copying: "Up to date · copied 5 min ago" and Copy now,
/// which catches up with each of your devices in turn (the one Sync now of
/// before). Hidden until this device has copied from it.
struct DeviceCopyingSection: View {
    let device: MeshDevice
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var copy = MeshCopyV2Service.shared
    /// Re-read once a minute so "copied 5 min ago" moves on by itself.
    @State private var now = Int(Date().timeIntervalSince1970)
    private static let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        let rows = MeshSyncStatus.rows(devices: [device], sync: copy.syncState, progress: copy.progress, now: now)
        Section {
            if let line = DevicesPageLogic.copyLine(rows.first) {
                Text(line)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            } else {
                Text("Not copied yet. It copies on its own every 15 minutes while Nostr Vault is open and it's connected.")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
            Button("Copy now") { copy.syncNow() }
                .buttonStyle(.borderless)
                .disabled(!MeshSyncStatus.syncEnabled(setupDone: configService.config.hasCompletedSetup,
                                                      rows: rows, sync: copy.syncState))
        } header: {
            Text("Copying")
        }
        .onReceive(Self.tick) { now = Int($0.timeIntervalSince1970) }
        .onChange(of: copy.syncState) { _, _ in now = Int(Date().timeIntervalSince1970) }
    }
}
