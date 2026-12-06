import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Share group, for every member (Logen 2026-12-04, one-tap join Q3): the
/// app link, the group's `nostr:naddr` (when its relay's key is known) and
/// `host'id` (`GroupLink.shareText`). No invite code: a closed group's
/// admins make one with Share invite. Android twin: GroupInfoScreen.kt.
struct GroupShareSection: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @State private var copied = false

    private var text: String {
        GroupLink.shareText(name: groups.displayName(ref), ref: ref, relayKey: groups.relayKeyHex(ref))
    }

    var body: some View {
        Section {
            ShareLink(item: text) { Label("Share group", systemImage: "square.and.arrow.up") }
            Button(action: copy) {
                Label(copied ? "Copied" : "Copy group link", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
        } footer: {
            if groups.states[ref]?.info?.isClosed == true {
                Text("It's a closed group: people who open the link can ask to join, but Nostr Vault can't approve requests yet. Share an invite to let them in.")
            }
        }
    }

    private func copy() {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copied = true
    }
}
