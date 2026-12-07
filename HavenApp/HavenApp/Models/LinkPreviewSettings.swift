import Foundation

/// Settings › Privacy › Load Link Previews. On (the default), this device
/// fetches each link's page, YouTube title and thumbnail. Off, it makes no
/// request for a preview at all and every link shows the plain domain card.
/// Per device, like Open Links in Nostr Vault. Android: HavenConfig.loadLinkPreviews.
enum LinkPreviewSettings {
    static let enabledKey = "linkPreviews.load"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}
