import SwiftUI

/// The share actions for a Nostr song, for a menu or a context menu:
/// Post about this (opens compose with the song's card), the system share
/// sheet, Copy link (nostrvault.app) and Copy naddr.
struct NostrSongShareItems: View {
    /// `kind:pubkey:d`.
    let address: String
    let title: String
    let artist: String
    /// Opens compose with this text.
    let onPost: (String) -> Void

    private var naddr: String? {
        SongShare.naddr(address: address, relays: ConfigService.shared.config.writeRelays)
    }

    var body: some View {
        let naddr = naddr
        Button {
            onPost(SongShare.noteText(title: title, artist: artist, naddr: naddr))
        } label: {
            Label("Post about this", systemImage: "square.and.pencil")
        }
        if let naddr, let link = SongShare.link(naddr: naddr) {
            ShareLink(item: link, subject: Text(title), message: Text("\(title) by \(artist)")) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button {
                PlatformClipboard.copy(link.absoluteString)
                ActionToastManager.shared.show(icon: "link", message: "Link copied")
            } label: {
                Label("Copy link", systemImage: "link")
            }
            Button {
                PlatformClipboard.copy("nostr:" + naddr)
                ActionToastManager.shared.show(icon: "doc.on.doc", message: "naddr copied")
            } label: {
                Label("Copy naddr", systemImage: "doc.on.doc")
            }
        }
    }
}
