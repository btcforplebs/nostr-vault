#if os(macOS)
import SwiftUI

/// "Host a site" on the Mac's Mesh page: one nsite from this Mac at
/// `http://<FIPS Node npub>.fips:8080/` (`NsiteHost`).
struct NsiteHostSection: View {
    @ObservedObject private var host = NsiteHost.shared
    @State private var copied = false

    var body: some View {
        Section {
            switch host.phase {
            case .idle, .previewing:
                Text("A folder with index.html at the top, or a .zip of one. You preview it first. Hosting saves it to your Vault, publishes it as your nsite, and opens it to anyone on the FIPS mesh at this Mac's node address.")
                    .font(.appCaption).foregroundStyle(.secondary)
                Button("Host a site…") { host.pick() }
                if !host.mayHost {
                    Text(NsiteHostLogic.needsRemoteSignerLine).font(.appCaption).foregroundStyle(.secondary)
                }
            case .preparing:
                ProgressView("Opening the site…").controlSize(.small)
            case .working(let step):
                ProgressView(step).controlSize(.small)
            case .hosting(let link):
                Label("Hosting on the mesh", systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.green)
                Text(link).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button(copied ? "Copied" : "Copy link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                        copied = true
                    }
                    Button("Stop hosting", role: .destructive) { host.stopHosting() }
                }
                Text("Open on a device with FIPS Node running. It stays up while Nostr Vault is open.")
                    .font(.appCaption).foregroundStyle(.secondary)
            case .failed(let why):
                Text(why).foregroundStyle(.red)
                Button("Host a site…") { host.pick() }
            }
        } header: {
            Text("Host a site")
        }
        .sheet(isPresented: Binding(get: { if case .previewing = host.phase { return true }; return false },
                                    set: { if !$0, case .previewing = host.phase { host.cancel() } })) {
            if case let .previewing(url, count) = host.phase {
                NsitePreviewSheet(url: url, fileCount: count, mayHost: host.mayHost,
                                  onHost: { host.host() }, onCancel: { host.cancel() })
            }
        }
        .onChange(of: host.phase) { _ in copied = false }
    }
}
#endif
