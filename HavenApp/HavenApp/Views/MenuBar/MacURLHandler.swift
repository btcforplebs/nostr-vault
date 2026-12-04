#if os(macOS)
import AppKit

/// Links the system hands the Mac app (one-tap join part 1). Before this the
/// Mac routed no `nostrvault://` or `nostr:` link at all.
///
/// - A group (`nostrvault://group?ref=…&code=…`, or `nostr:naddr1…` of a
///   kind 39000) opens the main window with the group's preview
///   (`GroupPreviewInbox`, parked so a cold start still shows it).
/// - Any other link just brings the main window forward: profiles and notes
///   have no Mac route yet, and a link must not do nothing at all.
/// iOS twin: NVDeepLinkRouter (HavenApp-iOS/NVWidgetBridge.swift).
@MainActor
enum MacURLHandler {
    static func open(_ urls: [URL]) {
        guard ConfigService.shared.config.hasCompletedSetup else { return }
        for url in urls {
            if let group = GroupLink.parse(url: url, allowLoopbackWS: GroupService.allowLoopback) {
                GroupPreviewInbox.shared.open(group)
                break
            }
        }
        MacWindow.openMainFromAppKit()
    }
}
#endif
