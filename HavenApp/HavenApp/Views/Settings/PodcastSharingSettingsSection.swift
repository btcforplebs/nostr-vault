import SwiftUI

/// "Share my shows": whether your podcast subscriptions (kind 10054) are
/// public or encrypted to you. Off by default; this is its only switch
/// (Logen 2026-12-01). Android twin: `PodcastSharingSettingsSection.kt` in
/// PrivacySettingsScreen.
struct PodcastSharingSettingsSection: View {
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        Section {
            Toggle("Share My Shows", isOn: Binding(get: { store.isShared }, set: { store.setShared($0) }))
                .disabled(!store.canEdit || store.isSaving)
        } header: {
            Text("Podcasts")
        } footer: {
            Text("On, the shows you subscribe to are public, so people who follow you can find them. Off, the list is encrypted and only you can read it.")
        }
        .task(id: config.activeAccountHexPubkey) { await store.refresh() }
    }
}
