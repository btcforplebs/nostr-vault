#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// ⌘V in a Mac chat (DM thread, group chat) attaches what the clipboard
/// holds when it is media: a photo or video copied in another app, or photo
/// and video files copied in Finder. Anything else (words, a link, other
/// files) is handed on to the focused text field as a normal paste, so typing
/// and pasting text never change. The Mac twin of iPad's
/// `PastesClipboardImage`, which binds ⌘V only while an image is copied;
/// the Mac has no clipboard-changed notification, so the key is always bound
/// here and decides at the moment it is pressed.
struct MacPastesClipboardMedia: ViewModifier {
    /// Called with one provider per copied photo or video file.
    let onFiles: ([NSItemProvider]) -> Void
    /// Called when the clipboard holds image data and no text (a copied photo).
    let onImage: () -> Void

    func body(content: Content) -> some View {
        content.background {
            Button("Paste", action: paste)
                .keyboardShortcut("v", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func paste() {
        let board = NSPasteboard.general
        let urls = (board.readObjects(forClasses: [NSURL.self],
                                      options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty, urls.allSatisfy(Self.isMediaFile) {
            onFiles(urls.compactMap { NSItemProvider(contentsOf: $0) })
        } else if urls.isEmpty,
                  ComposePasteRule.pastesMedia(types: board.types?.map(\.rawValue) ?? []) {
            onImage()
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
    }

    private static func isMediaFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }
}
#endif
