#if os(macOS)
import SwiftUI
import WebKit

/// The picked site in a web view, served on loopback through the same
/// manifest routing the mesh will use. Nothing is saved or published until
/// Host.
struct NsitePreviewSheet: View {
    let url: URL
    let fileCount: Int
    /// Off unless the account signs with a remote signer.
    let mayHost: Bool
    let onHost: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview").font(.headline)
                    Text(mayHost ? "\(fileCount) file\(fileCount == 1 ? "" : "s"). Not hosted yet."
                                 : NsiteHostLogic.needsRemoteSignerLine)
                        .font(.appCaption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Host", action: onHost).keyboardShortcut(.defaultAction).disabled(!mayHost)
            }
            .padding(12)
            Divider()
            PreviewWebView(url: url)
        }
        .frame(minWidth: 820, minHeight: 600)
    }
}

private struct PreviewWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
