#if os(macOS)
import SwiftUI
import WebKit

/// The picked site in a web view, served on loopback through the same
/// manifest routing the mesh will use: a new site with its name to fill in,
/// or an update with what it changes. Nothing is saved or published until
/// Host or Update.
struct NsitePreviewSheet: View {
    let preview: NsiteHost.Preview
    /// Off unless the account signs with a remote signer.
    let mayHost: Bool
    let nameProblem: (String) -> String?
    let onHost: (String) -> Void
    let onCancel: () -> Void
    @State private var name: String

    init(preview: NsiteHost.Preview, mayHost: Bool, nameProblem: @escaping (String) -> String?,
         onHost: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.preview = preview
        self.mayHost = mayHost
        self.nameProblem = nameProblem
        self.onHost = onHost
        self.onCancel = onCancel
        _name = State(initialValue: preview.suggestedName)
    }

    private var problem: String? { preview.update == nil ? nameProblem(name) : nil }
    private var line: String {
        if !mayHost { return NsiteHostLogic.needsRemoteSignerLine }
        if let update = preview.update { return update.changes.line }
        return problem ?? "\(preview.fileCount) file\(preview.fileCount == 1 ? "" : "s"). Not hosted yet."
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.update.map { "Update \($0.name)" } ?? "Preview").font(.headline)
                    Text(line).font(.appCaption).foregroundStyle(.secondary)
                }
                Spacer()
                if preview.update == nil {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(preview.update == nil ? "Host" : "Update") { onHost(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!mayHost || problem != nil || preview.update?.changes.isEmpty == true)
            }
            .padding(12)
            Divider()
            PreviewWebView(url: preview.url)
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
