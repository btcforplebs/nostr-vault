import SwiftUI

/// Lookups that send a request signed by your key to a third party, naming
/// whose profile or which article you are looking at. Each is off until
/// turned on here. Follower Counts from Vertex lives in Appearance, beside
/// the profile counts it changes (Logen 8bc5402e). Android: PrivacySettingsScreen.kt.
struct PrivacySettingsView: View {
    @EnvironmentObject var configService: ConfigService
    @AppStorage(InAppBrowser.openLinksKey) private var openLinksInApp = true
    @AppStorage(LinkPreviewSettings.enabledKey) private var loadLinkPreviews = true

    var body: some View {
        Form {
            Section {
                Toggle("Open Links in Nostr Vault", isOn: $openLinksInApp)
                Toggle("Load Link Previews", isOn: $loadLinkPreviews)
            } header: {
                Text("Links")
            } footer: {
                Text("On, web links open in Nostr Vault's own browser, which keeps nothing after you close it. Off, they open in your default browser. .fips sites always open in Nostr Vault, over the mesh, so their address never goes to the internet.\n\nPreviews are fetched by this device from the linked site. That site sees your IP address. Off, a link shows only its domain and nothing is fetched.")
            }

            Section {
                Toggle(isOn: $configService.config.fanfaresAutoCheck) {
                    Text("Check Fanfares Articles").settingInfo(.privacyFanfares)
                }
            } header: {
                Text("Articles")
            } footer: {
                Text("Off, a locked Fanfares article opens when you tap Already unlocked?")
            }

            PodcastSharingSettingsSection()
        }
        .warmFormBackground()
    }
}
