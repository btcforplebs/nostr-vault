import SwiftUI

/// A tapped post link's sheet, over whatever is on top: links sit in text on
/// screens and sheets that have no place of their own to open a post.
@MainActor
enum PostSheet {
    /// `content` gets the action that closes the sheet.
    static func show<Content: View>(@ViewBuilder _ content: (_ close: @escaping () -> Void) -> Content) {
        #if os(iOS)
        guard let top = InAppBrowser.topViewController() else { return }
        weak var host: UIViewController?
        let controller = UIHostingController(rootView: shared(content { host?.dismiss(animated: true) }))
        host = controller
        top.present(controller, animated: true)
        #else
        guard let parent = NSApp.keyWindow else { return }
        weak var sheet: NSWindow?
        let controller = NSHostingController(rootView: shared(content {
            if let sheet { sheet.sheetParent?.endSheet(sheet) }
        }).frame(width: 560, height: 640))
        let window = NSWindow(contentViewController: controller)
        sheet = window
        parent.beginSheet(window)
        #endif
    }

    private static func shared(_ content: some View) -> some View {
        content
            .environmentObject(NostrService.shared)
            .environmentObject(ConfigService.shared)
            .environmentObject(RelayProcessManager.shared)
            .hashtagLinks()
    }
}
